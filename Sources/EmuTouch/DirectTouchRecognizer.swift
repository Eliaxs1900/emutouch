import AppKit

/// Reconocedor que nunca "reconoce" un gesto concreto: solo existe para recibir
/// los toques directos de la pantalla táctil del Mac. En macOS 27 los toques
/// directos únicamente llegan a las apps a través de reconocedores de gestos
/// (no pasan por mouseDown/sendEvent), y por eso el emulador — que es una app
/// Qt basada en eventos de ratón — solo ve un puntero único.
final class DirectTouchRecognizer: NSGestureRecognizer {
    var onTouches: ((NSEvent) -> Void)?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = [.direct]
        delaysPrimaryMouseButtonEvents = false
        delaysSecondaryMouseButtonEvents = false
    }

    required init?(coder: NSCoder) { fatalError() }

    private func activeCount(_ event: NSEvent) -> Int {
        guard let v = view else { return 0 }
        return event.touches(matching: .touching, in: v).count
    }

    override func touchesBegan(with event: NSEvent) {
        onTouches?(event)
        state = (state == .possible) ? .began : .changed
    }

    override func touchesMoved(with event: NSEvent) {
        onTouches?(event)
        if state == .began || state == .changed { state = .changed }
    }

    override func touchesEnded(with event: NSEvent) {
        onTouches?(event)
        if activeCount(event) == 0 { state = .ended } else if state == .began || state == .changed { state = .changed }
    }

    override func touchesCancelled(with event: NSEvent) {
        onTouches?(event)
        state = .cancelled
    }
}
