/// Sends Humanist a message.
export const tell = message => window.webkit?.messageHandlers?.draft?.postMessage(message)
