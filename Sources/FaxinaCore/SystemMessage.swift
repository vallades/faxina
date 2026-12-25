import Foundation

/// System errors in Portuguese. `strerror` and `localizedDescription` answer in
/// English for a command line program, so their text never reaches the user.
enum SystemMessage {
    static func describe(errno code: Int32) -> String {
        switch code {
        case EACCES, EPERM: "sem permissão"
        case ENOENT: "não existe"
        case ENOTDIR: "não é uma pasta"
        case EISDIR: "é uma pasta"
        case ELOOP: "há um link simbólico no caminho"
        case ENAMETOOLONG: "caminho longo demais"
        case ENOSPC, EDQUOT: "sem espaço em disco"
        case EROFS: "o volume é somente leitura"
        case EMFILE, ENFILE: "há arquivos abertos demais"
        case EIO: "erro de leitura do disco"
        case EDEADLK: "o conteúdo ainda está só no iCloud"
        default: "erro \(code) do sistema"
        }
    }

    static func describe(_ error: any Error) -> String {
        let error = error as NSError
        if let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError, cause.domain == NSPOSIXErrorDomain {
            return describe(errno: Int32(cause.code))
        }
        switch (error.domain, error.code) {
        case (NSPOSIXErrorDomain, let code):
            return describe(errno: Int32(code))
        case (NSCocoaErrorDomain, NSFileReadNoPermissionError),
             (NSCocoaErrorDomain, NSFileWriteNoPermissionError):
            return "sem permissão"
        case (NSCocoaErrorDomain, NSFileNoSuchFileError),
             (NSCocoaErrorDomain, NSFileReadNoSuchFileError):
            return "não existe"
        case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError):
            return "sem espaço em disco"
        case (NSCocoaErrorDomain, NSFileWriteVolumeReadOnlyError):
            return "o volume é somente leitura"
        case (NSCocoaErrorDomain, NSFeatureUnsupportedError):
            return "este disco não tem Lixeira"
        default:
            return "erro \(error.code) (\(error.domain))"
        }
    }
}
