import MailKit

final class MailExtension: NSObject, MEExtension {
    func handlerForMessageSecurity() -> any MEMessageSecurityHandler {
        return MessageSecurityHandler.shared
    }
}
