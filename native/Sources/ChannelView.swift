import SwiftUI

/// A live channel's own page: the logo, what it is, and the row that starts it.
struct ChannelView: View {
    let item: MediaItem
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav
    @State private var programs: [Program] = []
    @State private var more = false
    @State private var playFrame: CGRect = .zero

    var body: some View {
        VStack(spacing: 0) {
            TopBar(share: item.name)
            ScrollView {
                VStack(spacing: 14) {
                    logo
                    Text(L("مباشر", "Live"))
                        .font(.system(size: 16, weight: .semibold))
                    Text(L("قناة مباشرة", "Live Channel"))
                        .font(.system(size: 20, weight: .bold))
                    Text("CHANNEL " + item.name)
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Button {
                        withAnimation(Nav.motion) { more.toggle() }
                    } label: {
                        Text(more ? L("أقل", "Less") : L("المزيد", "More"))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                    if more { guide }
                    row
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 28)
                .padding(.bottom, 80)
            }
            .scrollIndicators(.hidden)
        }
        .task(id: item.id) { await loadGuide() }
    }

    private var logo: some View {
        RemoteImage(url: item.image, fill: false, placeholder: "tv", size: 480, title: item.name)
            .frame(width: 210, height: 132)
    }

    @ViewBuilder
    private var guide: some View {
        if programs.isEmpty {
            Text(L("مفيش دليل برامج", "No programme guide"))
                .font(.system(size: 14))
                .foregroundStyle(Theme.dimText)
        } else {
            VStack(spacing: 0) {
                ForEach(Array(programs.enumerated()), id: \.offset) { index, program in
                    HStack(spacing: 12) {
                        Text(program.start.formatted(date: .omitted, time: .shortened))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Theme.dimText)
                            .frame(width: 62, alignment: .leading)
                        Text(program.title)
                            .font(.system(size: 15))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    if index < programs.count - 1 {
                        Rectangle().fill(Theme.line.opacity(0.8))
                            .frame(height: 1)
                            .padding(.leading, 16)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.line.opacity(0.7), lineWidth: 1))
            .padding(.horizontal, 16)
        }
    }

    private var row: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                Text(L("مباشر", "Live"))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.dimText)
            }
            Spacer(minLength: 8)
            GeometryReader { proxy in
                Button { play(from: proxy.frame(in: .global)) } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Theme.accent))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("شغّل", "Play"))
                .onAppear { playFrame = proxy.frame(in: .global) }
            }
            .frame(width: 34, height: 34)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(Theme.line.opacity(0.7), lineWidth: 1))
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
        .onTapGesture { play(from: playFrame) }
    }

    private func play(from rect: CGRect) {
        guard let video = store.playable(item) else { return }
        store.playFrom(video, queue: [], rect: rect)
    }

    private func loadGuide() async {
        guard let api = store.api else { return }
        programs = (try? await api.epg(item.streamID)) ?? []
    }
}
