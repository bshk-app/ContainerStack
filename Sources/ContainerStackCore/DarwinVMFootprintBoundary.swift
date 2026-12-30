import Darwin

struct DarwinVMFootprintBoundary: VMFootprintReader.Boundary {
    typealias Failure = VMFootprintReader.Failure
    typealias Identity = VMFootprintReader.Identity
    typealias VnodePath = VMFootprintReader.VnodePath

    private let uid = getuid()

    func canonicalPath(_ path: String) throws(Failure) -> String {
        guard let resolved = realpath(path, nil) else { throw .systemCall("realpath", errno) }
        defer { free(resolved) }
        guard let value = String(validatingCString: resolved) else { throw .invalidPath(path) }
        return value
    }

    func processIDs() throws(Failure) -> [Int32] {
        let operation = "proc_listpids"
        errno = 0
        let size = proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)
        guard size > 0 else { throw .systemCall(operation, errno) }
        return try readArray(
            of: pid_t(0), capacity: Int(size) / MemoryLayout<pid_t>.stride + 64, operation: operation
        ) { buffer in
            proc_listpids(UInt32(PROC_UID_ONLY), uid, buffer.baseAddress, Int32(buffer.count))
        }
    }

    func identity(_ pid: Int32) throws(Failure) -> Identity {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        errno = 0
        let bytes = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard bytes == size else { throw processFailure("PROC_PIDTBSDINFO", code: errno) }
        guard info.pbi_uid == uid else { throw .systemCall("PROC_PIDTBSDINFO", EPERM) }
        guard info.pbi_status != UInt32(SZOMB) else { throw .processGone }
        let bsdName = withUnsafeBytes(of: &info.pbi_name) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
        return Identity(
            pid: pid, startSeconds: info.pbi_start_tvsec, startMicroseconds: info.pbi_start_tvusec, bsdName: bsdName)
    }

    func executable(_ pid: Int32) throws(Failure) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        errno = 0
        let size = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard size > 0 else { throw processFailure("proc_pidpath", code: errno) }
        return try decodePath(buffer).get()
    }

    func vnodeDescriptors(_ pid: Int32) throws(Failure) -> [Int32] {
        let descriptors = try readArray(of: proc_fdinfo(), capacity: 64, operation: "PROC_PIDLISTFDS") { buffer in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer.baseAddress, Int32(buffer.count))
        }
        return descriptors.filter { $0.proc_fdtype == PROX_FDTYPE_VNODE }.map(\.proc_fd)
    }

    func vnodePath(_ pid: Int32, descriptor: Int32) -> VnodePath? {
        try? readVnodePath(pid, descriptor: descriptor)
    }

    func readVnodePath(_ pid: Int32, descriptor: Int32) throws(Failure) -> VnodePath? {
        var info = vnode_fdinfowithpath()
        let size = Int32(MemoryLayout.size(ofValue: info))
        errno = 0
        guard proc_pidfdinfo(pid, descriptor, PROC_PIDFDVNODEPATHINFO, &info, size) == size else {
            let code = errno
            if code == EBADF { return nil }
            throw processFailure("PROC_PIDFDVNODEPATHINFO", code: code)
        }

        let decoded = withUnsafeBytes(of: &info.pvip.vip_path) { buffer in
            decodePath(buffer.bindMemory(to: CChar.self))
        }
        let path = try decoded.get()
        guard path.hasPrefix("/") else { throw .invalidPath(path) }

        let openFile = info.pvip.vip_vi.vi_stat
        return VnodePath(
            path: path, isCurrent: isCurrentVnodePath(path, device: openFile.vst_dev, inode: openFile.vst_ino))
    }

    func isCurrentVnodePath(_ path: String, device: UInt32, inode: UInt64) -> Bool {
        var namedFile = stat()
        return lstat(path, &namedFile) == 0
            && namedFile.st_ino == inode
            && UInt32(bitPattern: namedFile.st_dev) == device
    }

    func physicalFootprint(_ pid: Int32) throws(Failure) -> UInt64 {
        var usage = rusage_info_v4()
        errno = 0
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard result == 0 else { throw processFailure("proc_pid_rusage", code: errno) }
        return usage.ri_phys_footprint
    }

    private func processFailure(_ operation: String, code: Int32) -> Failure {
        code == ESRCH ? .processGone : .systemCall(operation, code)
    }

    private func decodePath(_ bytes: some Collection<CChar>) -> Result<String, Failure> {
        let utf8 = bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        guard !utf8.isEmpty, utf8.count < bytes.count, let path = String(validating: utf8, as: UTF8.self) else {
            return .failure(.invalidPath(String(decoding: utf8, as: UTF8.self)))
        }
        return .success(path)
    }

    private func readArray<Element>(
        of placeholder: Element, capacity: Int, operation: String,
        read: (UnsafeMutableRawBufferPointer) -> Int32
    ) throws(Failure) -> [Element] {
        let stride = MemoryLayout<Element>.stride
        var capacity = capacity
        while capacity <= Int(Int32.max) / stride {
            var entries = [Element](repeating: placeholder, count: capacity)
            errno = 0
            let bytes = Int(entries.withUnsafeMutableBytes(read))
            let code = errno
            guard bytes >= 0, bytes != 0 || code == 0 else { throw processFailure(operation, code: code) }
            guard bytes < capacity * stride else {
                capacity *= 2
                continue
            }
            guard bytes.isMultiple(of: stride) else { throw .systemCall(operation, EIO) }
            return Array(entries.prefix(bytes / stride))
        }
        throw .systemCall(operation, EOVERFLOW)
    }
}
