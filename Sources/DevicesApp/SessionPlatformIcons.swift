import DevicesCore
import SwiftUI

struct SessionPlatformIcons: View {
    let members: [GroupMember]

    private let diameter: CGFloat = 24

    var body: some View {
        HStack(spacing: -diameter / 3) {
            if members.contains(where: { $0.platform == .simulator }) {
                badge("iOS") {
                    Image(systemName: "apple.logo")
                        .font(.system(size: 13, weight: .medium))
                        .offset(x: -0.5, y: -1)
                }
            }
            if members.contains(where: { $0.platform == .android }) {
                badge("Android") {
                    androidIcon
                }
            }
        }
        .fixedSize()
    }

    private func badge(_ title: String, @ViewBuilder icon: () -> some View) -> some View {
        icon()
            .foregroundStyle(.primary)
            .frame(width: diameter, height: diameter, alignment: .center)
            .background(Color(nsColor: .controlBackgroundColor), in: Circle())
            .overlay { Circle().strokeBorder(.primary.opacity(0.24), lineWidth: 1) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isImage)
            .help(title)
    }

    private var androidIcon: some View {
        Canvas { context, size in
            let head = Path { path in
                path.move(to: CGPoint(x: 0.5, y: 12))
                path.addQuadCurve(to: CGPoint(x: 7, y: 5), control: CGPoint(x: 1, y: 5))
                path.addQuadCurve(to: CGPoint(x: 13.5, y: 12), control: CGPoint(x: 13, y: 5))
                path.closeSubpath()
                path.addEllipse(in: CGRect(x: 3.8, y: 8.4, width: 1.5, height: 1.5))
                path.addEllipse(in: CGRect(x: 8.7, y: 8.4, width: 1.5, height: 1.5))
            }
            let antennae = Path { path in
                path.move(to: CGPoint(x: 4.2, y: 6))
                path.addLine(to: CGPoint(x: 2.5, y: 3.2))
                path.move(to: CGPoint(x: 9.8, y: 6))
                path.addLine(to: CGPoint(x: 11.5, y: 3.2))
            }
            let antennaStroke = StrokeStyle(lineWidth: 1, lineCap: .round)
            let bounds = head.boundingRect.union(antennae.strokedPath(antennaStroke).boundingRect)
            var centeredContext = context
            centeredContext.translateBy(x: size.width / 2 - bounds.midX, y: size.height / 2 - bounds.midY)
            centeredContext.fill(head, with: .foreground, style: FillStyle(eoFill: true))
            centeredContext.stroke(antennae, with: .foreground, style: antennaStroke)
        }
        .frame(width: 14, height: 14)
    }
}
