import SwiftUI

/// Side by side on a wide iPad window, stacked everywhere else.
struct WideColumns<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.isWideLayout) private var wide

    var body: some View {
        if wide {
            HStack(alignment: .top, spacing: Metrics.xl) {
                VStack(alignment: .leading, spacing: Metrics.xl, content: leading)
                    .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: Metrics.xl, content: trailing)
                    .frame(maxWidth: .infinity)
            }
        } else {
            VStack(alignment: .leading, spacing: Metrics.xl) {
                leading()
                trailing()
            }
        }
    }
}

