import SwiftUI

enum RecentPeriod: String, CaseIterable {
    case today = "今天"
    case yesterday = "昨天"
    case week = "过去 7 天"
    case earlier = "更早"

    var path: GroupPath { GroupPath(segments: [.text("recentFiles"), .text(rawValue)]) }

    init(opened: Date, now: Date, calendar: Calendar) {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: opened),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ...0: self = .today
        case 1: self = .yesterday
        case 2...6: self = .week
        default: self = .earlier
        }
    }
}

extension RecentFile {
    func groupPath() -> GroupPath {
        RecentPeriod(opened: opened, now: .now, calendar: .current).path
    }
}

extension GroupedSnapshot {
    // Input is already ordered by Spotlight usage time. Ordinary folder
    // sorting, manual pins and saved groups must not change this order.
    static func recentFiles(_ items: [BrowserItem], now: Date, calendar: Calendar = .current) -> Self {
        let key = GroupKey.attribute(id: "recentFiles.opened", label: "上次打开")
        let buckets = Dictionary(grouping: items) { item in
            RecentPeriod(opened: item.recentFile?.opened ?? .distantPast, now: now, calendar: calendar)
        }
        var total = GroupSummary()
        var groups: [GroupNode] = []
        for period in RecentPeriod.allCases {
            guard let members = buckets[period] else { continue }
            var summary = GroupSummary()
            for item in members { summary.merge(.from(item: item)) }
            total.merge(summary)
            groups.append(GroupNode(path: period.path, depth: 0, key: key, value: .text(period.rawValue),
                                    summary: summary, children: [], items: members))
        }
        return GroupedSnapshot(groupSpec: GroupSpec(levels: [.desc(key)]), sortSpec: .default,
                               summary: total, groups: groups, orderedItems: items)
    }
}

struct RecentFileColumns: View {
    let item: BrowserItem?
    let width: CGFloat
    let rule: FolioColumnRule
    @Environment(\.folioRowMetrics) private var metrics

    static func folder(_ item: BrowserItem?, metrics: FolioRowMetrics) -> some View {
        HStack(spacing: FolioVisualStyle.Spacing.small) {
            if let parent = item?.recentFile?.url.deletingLastPathComponent() {
                Image(systemName: "folder").fileIconSize(metrics.iconSize).foregroundStyle(.tint)
                Text(verbatim: parent.lastPathComponent.isEmpty ? "/" : parent.lastPathComponent)
                    .truncationMode(.middle)
                    .help(parent.path)
            } else {
                Text("所在文件夹")
            }
        }
    }

    static func opened(_ item: BrowserItem?) -> some View {
        HStack(spacing: FolioVisualStyle.Spacing.small) {
            if let date = item?.recentFile?.opened {
                if Calendar.current.isDateInToday(date) || Calendar.current.isDateInYesterday(date) {
                    Text(date, style: .time)
                } else {
                    Text(date, format: .dateTime.year().month(.twoDigits).day(.twoDigits))
                }
            } else {
                Text("上次打开")
                Image(systemName: "chevron.down").font(.caption2)
            }
        }
    }

    var body: some View {
        if width >= 480 {
            Self.folder(item, metrics: metrics)
            .frame(width: min(250, width * 0.24), alignment: .leading)
            .modifier(rule)
        }
        if width >= 300 {
            Self.opened(item)
            .frame(width: 115, alignment: .leading)
            .modifier(rule)
        }
        if width >= 570 {
            Text(item?.sizeLabel ?? "大小")
                .frame(width: 80, alignment: .trailing)
                .modifier(rule)
        }
    }
}
