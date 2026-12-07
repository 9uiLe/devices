import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {}

@objc(InteractionScene)
final class InteractionScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = InteractionController()
        window.makeKeyAndVisible()
        self.window = window
    }
}

final class InteractionController: UIViewController, UIScrollViewDelegate {
    private let status = UILabel()
    private let button = UIButton(type: .system)
    private let field = UITextField()
    private let scrollStatus = UILabel()
    private let animationStatus = UILabel()
    private let scroll = UIScrollView()
    private let rows = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        status.text = "Fixture ready"
        status.textAlignment = .center
        button.setTitle("Tap me", for: .normal)
        button.addAction(UIAction { [weak self] _ in
            self?.status.text = "Tap received"
            self?.animate()
        }, for: .touchUpInside)
        field.placeholder = "Fixture text"
        field.borderStyle = .roundedRect
        field.keyboardType = .asciiCapable
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.addAction(UIAction { [weak self] _ in
            self?.status.text = "Text focused"
        }, for: .editingDidBegin)
        field.addAction(UIAction { [weak self] _ in
            self?.status.text = self?.field.text
        }, for: .editingChanged)
        scrollStatus.text = "Swipe here"
        scrollStatus.textAlignment = .center
        animationStatus.textAlignment = .center
        scroll.delegate = self
        scroll.backgroundColor = .secondarySystemBackground
        rows.axis = .vertical
        rows.distribution = .fillEqually
        for number in 1...20 {
            let row = UILabel()
            row.text = "Row \(number)"
            row.textAlignment = .center
            rows.addArrangedSubview(row)
        }
        scroll.addSubview(rows)
        for item in [status, button, field, scrollStatus, scroll, animationStatus] {
            view.addSubview(item)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        func frame(centerY: CGFloat, height: CGFloat) -> CGRect {
            CGRect(x: bounds.width * 0.15, y: bounds.height * centerY - height / 2,
                   width: bounds.width * 0.7, height: height)
        }
        status.frame = frame(centerY: 0.18, height: 44)
        button.frame = frame(centerY: 0.28, height: 48)
        field.frame = frame(centerY: 0.40, height: 50)
        scrollStatus.frame = frame(centerY: 0.50, height: 40)
        scroll.frame = frame(centerY: 0.70, height: bounds.height * 0.32)
        animationStatus.frame = frame(centerY: 0.91, height: 44)
        rows.frame = CGRect(origin: .zero, size: CGSize(width: scroll.bounds.width, height: 1_000))
        scroll.contentSize = rows.bounds.size
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView.contentOffset.y > 30 {
            scrollStatus.text = "Swipe received"
        }
    }

    private func animate() {
        for frame in 1...12 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(frame * 250)) { [weak self] in
                self?.animationStatus.backgroundColor = frame.isMultiple(of: 2) ? .systemBlue : .systemYellow
                self?.animationStatus.text = frame == 12 ? "Animation complete" : "Frame \(frame)"
            }
        }
    }
}
