//
//  TerminalInputAccessoryView.swift
//  libghostty-spm
//

#if canImport(UIKit)
    #if !targetEnvironment(macCatalyst)
        import CoreGraphics
        import Foundation
        import UIKit

        @MainActor
        final class TerminalInputAccessoryView: UIView {
            weak var terminalView: UITerminalView?

            var style: TerminalInputAccessoryStyle = .default {
                didSet { refreshContent() }
            }

            private static let barHeight: CGFloat = 52
            private static let buttonSize: CGFloat = 36
            private static var preferredHeight: CGFloat {
                if #available(iOS 26, *) { barHeight + 8 } else { barHeight }
            }

            private let blurView = UIVisualEffectView(effect: makeBarEffect())
            private let scrollView = UIScrollView()
            private let stackView = UIStackView()
            private var keyButtons: [AccessoryButton] = []
            private var modifierButtons: [(TerminalStickyModifierState.Modifier, AccessoryButton)] = []

            init(terminalView: UITerminalView) {
                self.terminalView = terminalView
                super.init(frame: CGRect(x: 0, y: 0, width: 0, height: Self.preferredHeight))
                autoresizingMask = .flexibleWidth
                setupViews()
                refreshContent()
                terminalView.stickyModifiers.onBarChange = { [weak self] in
                    self?.refreshContent()
                }
            }

            @available(*, unavailable)
            required init?(coder _: NSCoder) {
                fatalError("init(coder:) has not been implemented")
            }

            override var intrinsicContentSize: CGSize {
                CGSize(width: UIView.noIntrinsicMetric, height: Self.preferredHeight)
            }

            func refreshContent() {
                let hasMarkedText = terminalView?.inputHandler.hasMarkedText ?? false
                keyButtons.forEach { $0.applyRegularStyle(style) }
                for (modifier, button) in modifierButtons {
                    let activation = terminalView?.stickyModifiers[modifier] ?? .inactive
                    button.applyModifierStyle(activation, isDisabled: hasMarkedText, style: style)
                }
            }

            func rebuildContent() {
                for view in stackView.arrangedSubviews {
                    stackView.removeArrangedSubview(view)
                    view.removeFromSuperview()
                }
                keyButtons.removeAll()
                modifierButtons.removeAll()

                let items = terminalView?.inputAccessoryItems ?? TerminalInputAccessoryItem.defaultItems
                for item in items {
                    stackView.addArrangedSubview(makeView(for: item))
                }
                refreshContent()
            }

            private func setupViews() {
                backgroundColor = .clear

                blurView.translatesAutoresizingMaskIntoConstraints = false
                blurView.clipsToBounds = true
                blurView.layer.cornerCurve = .continuous
                addSubview(blurView)

                var blurConstraints = [blurView.heightAnchor.constraint(equalToConstant: Self.barHeight)]
                if #available(iOS 26, *) {
                    blurView.layer.cornerRadius = Self.barHeight / 2
                    blurConstraints += [
                        blurView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
                        blurView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                        blurView.topAnchor.constraint(equalTo: topAnchor),
                    ]
                } else {
                    blurConstraints += [
                        blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
                        blurView.trailingAnchor.constraint(equalTo: trailingAnchor),
                        blurView.topAnchor.constraint(equalTo: topAnchor),
                        blurView.bottomAnchor.constraint(equalTo: bottomAnchor),
                    ]
                }
                NSLayoutConstraint.activate(blurConstraints)

                scrollView.translatesAutoresizingMaskIntoConstraints = false
                scrollView.showsHorizontalScrollIndicator = false
                scrollView.showsVerticalScrollIndicator = false
                scrollView.alwaysBounceHorizontal = true
                scrollView.clipsToBounds = true
                blurView.contentView.addSubview(scrollView)

                NSLayoutConstraint.activate([
                    scrollView.leadingAnchor.constraint(equalTo: blurView.contentView.leadingAnchor),
                    scrollView.trailingAnchor.constraint(equalTo: blurView.contentView.trailingAnchor),
                    scrollView.topAnchor.constraint(equalTo: blurView.contentView.topAnchor),
                    scrollView.bottomAnchor.constraint(equalTo: blurView.contentView.bottomAnchor),
                ])

                stackView.translatesAutoresizingMaskIntoConstraints = false
                stackView.axis = .horizontal
                stackView.alignment = .center
                stackView.spacing = 8
                scrollView.addSubview(stackView)

                NSLayoutConstraint.activate([
                    stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 10),
                    stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -10),
                    stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
                    stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
                    stackView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
                ])

                rebuildContent()
            }

            private func makeDivider() -> UIView {
                let view = UIView()
                view.translatesAutoresizingMaskIntoConstraints = false
                view.backgroundColor = .secondaryLabel.withAlphaComponent(0.28)
                view.layer.cornerRadius = 3
                NSLayoutConstraint.activate([
                    view.widthAnchor.constraint(equalToConstant: 6),
                    view.heightAnchor.constraint(equalToConstant: 6),
                ])
                return view
            }

            private func makeView(for item: TerminalInputAccessoryItem) -> UIView {
                switch item {
                case .ctrl: makeModifierButton(item: item, modifier: .ctrl)
                case .alt: makeModifierButton(item: item, modifier: .alt)
                case .command: makeModifierButton(item: item, modifier: .command)
                case .divider: makeDivider()
                default: makeKeyButton(item: item)
                }
            }

            private func makeModifierButton(
                item: TerminalInputAccessoryItem,
                modifier: TerminalStickyModifierState.Modifier,
            ) -> AccessoryButton {
                let button = AccessoryButton(size: Self.buttonSize) { [weak terminalView] in
                    terminalView?.stickyModifiers.toggle(modifier)
                }
                button.accessibilityLabel = item.title ?? ""
                button.setImage(UIImage(systemName: item.systemImage ?? ""), for: .normal)
                modifierButtons.append((modifier, button))
                return button
            }

            private func makeKeyButton(item: TerminalInputAccessoryItem) -> AccessoryButton {
                let title = item.title ?? ""
                let systemImage = item.systemImage
                let presentation = item.presentation
                let image: UIImage? = if case let .image(image, _) = presentation { image } else { nil }
                let fitsTitle = systemImage == nil && image == nil
                let button = AccessoryButton(size: Self.buttonSize, fitsTitle: fitsTitle) { [weak terminalView] in
                    terminalView?.performInputAccessoryItem(item)
                }
                button.accessibilityLabel = title

                if let systemImage {
                    button.setImage(UIImage(systemName: systemImage), for: .normal)
                } else if let image, image.isSymbolImage {
                    // SF Symbol renders as a centered glyph rather than filling the circle.
                    button.setImage(image, for: .normal)
                } else if let image {
                    button.contentHorizontalAlignment = .fill
                    button.contentVerticalAlignment = .fill
                    button.imageView?.contentMode = .scaleAspectFill
                    button.setImage(image, for: .normal)
                } else {
                    let label = if case let .text(text) = presentation { text } else { title }
                    var configuration = UIButton.Configuration.plain()
                    configuration.baseForegroundColor = .label
                    configuration.title = label
                    configuration.titleLineBreakMode = .byClipping
                    configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
                    configuration.attributedTitle = AttributedString(
                        label,
                        attributes: AttributeContainer([
                            .font: UIFont.monospacedSystemFont(ofSize: 13, weight: .semibold),
                        ]),
                    )
                    button.configuration = configuration
                }

                keyButtons.append(button)
                return button
            }

            private static func makeBarEffect() -> UIVisualEffect {
                // visionOS SDK lacks UIGlassEffect.
                #if !os(visionOS)
                    if #available(iOS 26, *) {
                        let effect = UIGlassEffect(style: .regular)
                        effect.isInteractive = true
                        return effect
                    }
                #endif
                return UIBlurEffect(style: .systemUltraThinMaterial)
            }
        }

        private final class AccessoryButton: UIButton {
            private let lockIndicator = UIView()

            init(size: CGFloat, fitsTitle: Bool = false, handler: @escaping () -> Void) {
                super.init(frame: .zero)

                translatesAutoresizingMaskIntoConstraints = false
                layer.cornerRadius = size / 2
                layer.cornerCurve = .continuous
                clipsToBounds = true

                tintColor = .label
                backgroundColor = UIColor.systemGray5.withAlphaComponent(0.92)

                titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
                imageView?.contentMode = .scaleAspectFit

                NSLayoutConstraint.activate([
                    fitsTitle
                        ? widthAnchor.constraint(greaterThanOrEqualToConstant: size)
                        : widthAnchor.constraint(equalToConstant: size),
                    heightAnchor.constraint(equalToConstant: size),
                ])
                if fitsTitle {
                    setContentHuggingPriority(.required, for: .horizontal)
                    setContentCompressionResistancePriority(.required, for: .horizontal)
                }

                lockIndicator.translatesAutoresizingMaskIntoConstraints = false
                lockIndicator.backgroundColor = tintColor
                lockIndicator.layer.cornerRadius = 1.5
                lockIndicator.isHidden = true
                addSubview(lockIndicator)

                NSLayoutConstraint.activate([
                    lockIndicator.centerXAnchor.constraint(equalTo: centerXAnchor),
                    lockIndicator.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
                    lockIndicator.widthAnchor.constraint(equalToConstant: 14),
                    lockIndicator.heightAnchor.constraint(equalToConstant: 3),
                ])

                addAction(UIAction { _ in handler() }, for: .touchUpInside)
            }

            @available(*, unavailable)
            required init?(coder _: NSCoder) {
                fatalError("init(coder:) has not been implemented")
            }

            func applyRegularStyle(_ style: TerminalInputAccessoryStyle) {
                isEnabled = true
                alpha = 1
                tintColor = style.regularForeground
                backgroundColor = style.regularBackground
                lockIndicator.isHidden = true
                lockIndicator.backgroundColor = tintColor
                configuration?.baseForegroundColor = tintColor
            }

            func applyModifierStyle(
                _ activation: TerminalStickyModifierState.Activation,
                isDisabled: Bool,
                style: TerminalInputAccessoryStyle,
            ) {
                isEnabled = !isDisabled
                alpha = isDisabled && activation == .inactive ? 0.45 : 1

                let isActive = activation != .inactive
                tintColor = isActive ? style.activeForeground : style.regularForeground
                backgroundColor = isActive ? style.activeBackground : style.regularBackground
                lockIndicator.isHidden = activation != .locked
                lockIndicator.backgroundColor = tintColor
                configuration?.baseForegroundColor = tintColor
            }
        }
    #endif
#endif
