import Foundation

/// Well-known services, built in so that typing a name fills in the rest. Deliberately without
/// prices: those change and differ by region, so they always come from the user.
public struct KnownService: Sendable, Equatable, Identifiable {
    public var name: String
    /// English category key; shown translated.
    public var category: String
    public var symbol: String
    /// Where the plan is managed.
    public var url: String
    public var aliases: [String]
    public var id: String { name }

    init(_ name: String, _ category: String, _ symbol: String, _ url: String, _ aliases: [String] = []) {
        self.name = name
        self.category = category
        self.symbol = symbol
        self.url = "https://" + url
        self.aliases = aliases
    }
}

public enum ServiceCatalog {
    public static let categories = ["AI", "Software", "Video", "Music", "Cloud Storage", "Hosting", "Reading", "Games", "Membership", "Other"]

    public static let all: [KnownService] = [
        KnownService("ChatGPT", "AI", "sparkles", "chatgpt.com", ["openai"]),
        KnownService("Claude", "AI", "sparkles", "claude.ai/settings/billing", ["anthropic"]),
        KnownService("Gemini", "AI", "sparkles", "one.google.com", ["google ai"]),
        KnownService("Perplexity", "AI", "sparkles", "www.perplexity.ai"),
        KnownService("Midjourney", "AI", "paintpalette", "www.midjourney.com/account"),
        KnownService("Cursor", "AI", "chevron.left.forwardslash.chevron.right", "cursor.com/dashboard"),
        KnownService("GitHub Copilot", "AI", "chevron.left.forwardslash.chevron.right", "github.com/settings/billing", ["copilot"]),
        KnownService("Grok", "AI", "sparkles", "grok.com", ["supergrok"]),
        KnownService("Kimi", "AI", "sparkles", "www.kimi.com"),
        KnownService("豆包", "AI", "sparkles", "www.doubao.com", ["doubao"]),
        KnownService("GitHub", "Software", "chevron.left.forwardslash.chevron.right", "github.com/settings/billing"),
        KnownService("JetBrains", "Software", "chevron.left.forwardslash.chevron.right", "account.jetbrains.com", ["intellij", "pycharm", "clion"]),
        KnownService("Notion", "Software", "doc.text", "www.notion.so"),
        KnownService("Obsidian", "Software", "doc.text", "obsidian.md/account"),
        KnownService("Overleaf", "Software", "function", "www.overleaf.com/user/subscription"),
        KnownService("Zotero", "Software", "books.vertical", "www.zotero.org/settings/storage"),
        KnownService("Grammarly", "Software", "text.badge.checkmark", "account.grammarly.com"),
        KnownService("DeepL", "Software", "character.bubble", "www.deepl.com/account"),
        KnownService("Microsoft 365", "Software", "square.grid.2x2", "account.microsoft.com/services", ["office 365", "office", "m365"]),
        KnownService("Adobe", "Software", "paintbrush", "account.adobe.com/plans", ["photoshop", "creative cloud", "lightroom"]),
        KnownService("Figma", "Software", "paintbrush", "www.figma.com"),
        KnownService("1Password", "Software", "key", "my.1password.com"),
        KnownService("Bitwarden", "Software", "key", "vault.bitwarden.com"),
        KnownService("Setapp", "Software", "square.grid.2x2", "my.setapp.com"),
        KnownService("WPS", "Software", "doc.text", "vip.wps.cn", ["wps会员"]),
        KnownService("Linear", "Software", "checklist", "linear.app"),
        KnownService("Todoist", "Software", "checklist", "app.todoist.com"),
        KnownService("Zoom", "Software", "video", "zoom.us/billing"),
        KnownService("Weights & Biases", "Software", "chart.xyaxis.line", "wandb.ai", ["wandb", "w&b"]),
        KnownService("Netflix", "Video", "play.rectangle", "www.netflix.com/account", ["奈飞", "网飞"]),
        KnownService("YouTube Premium", "Video", "play.rectangle", "www.youtube.com/paid_memberships", ["youtube", "油管"]),
        KnownService("Disney+", "Video", "play.rectangle", "www.disneyplus.com/account", ["disney plus", "迪士尼"]),
        KnownService("HBO Max", "Video", "play.rectangle", "www.max.com/account"),
        KnownService("Apple TV", "Video", "play.tv", "tv.apple.com", ["apple tv+"]),
        KnownService("哔哩哔哩", "Video", "play.rectangle", "account.bilibili.com", ["bilibili", "b站", "大会员"]),
        KnownService("爱奇艺", "Video", "play.rectangle", "www.iqiyi.com", ["iqiyi"]),
        KnownService("腾讯视频", "Video", "play.rectangle", "v.qq.com"),
        KnownService("优酷", "Video", "play.rectangle", "www.youku.com", ["youku"]),
        KnownService("芒果TV", "Video", "play.rectangle", "www.mgtv.com", ["芒果"]),
        KnownService("Spotify", "Music", "music.note", "www.spotify.com/account"),
        KnownService("Apple Music", "Music", "music.note", "music.apple.com"),
        KnownService("网易云音乐", "Music", "music.note", "music.163.com", ["网易云", "黑胶"]),
        KnownService("QQ音乐", "Music", "music.note", "y.qq.com", ["绿钻"]),
        KnownService("iCloud+", "Cloud Storage", "icloud", "www.icloud.com", ["icloud"]),
        KnownService("Google One", "Cloud Storage", "externaldrive", "one.google.com"),
        KnownService("Dropbox", "Cloud Storage", "externaldrive", "www.dropbox.com/account/plan"),
        KnownService("百度网盘", "Cloud Storage", "externaldrive", "pan.baidu.com", ["百度云"]),
        KnownService("阿里云盘", "Cloud Storage", "externaldrive", "www.alipan.com"),
        KnownService("夸克", "Cloud Storage", "externaldrive", "pan.quark.cn", ["夸克网盘"]),
        KnownService("Backblaze", "Cloud Storage", "externaldrive", "secure.backblaze.com"),
        KnownService("阿里云", "Hosting", "server.rack", "www.aliyun.com", ["aliyun"]),
        KnownService("腾讯云", "Hosting", "server.rack", "cloud.tencent.com"),
        KnownService("AWS", "Hosting", "server.rack", "console.aws.amazon.com/billing"),
        KnownService("Cloudflare", "Hosting", "server.rack", "dash.cloudflare.com"),
        KnownService("DigitalOcean", "Hosting", "server.rack", "cloud.digitalocean.com/account/billing"),
        KnownService("Vultr", "Hosting", "server.rack", "my.vultr.com/billing"),
        KnownService("Hetzner", "Hosting", "server.rack", "accounts.hetzner.com"),
        KnownService("AutoDL", "Hosting", "server.rack", "www.autodl.com/console"),
        KnownService("Namecheap", "Hosting", "globe", "www.namecheap.com/myaccount"),
        KnownService("Kindle Unlimited", "Reading", "book", "www.amazon.com/kindle-dbs/ku/ku-central", ["kindle"]),
        KnownService("微信读书", "Reading", "book", "weread.qq.com"),
        KnownService("得到", "Reading", "book", "www.dedao.cn"),
        KnownService("知乎", "Reading", "book", "www.zhihu.com", ["知乎盐选", "盐选"]),
        KnownService("Medium", "Reading", "book", "medium.com/me/settings"),
        KnownService("The Economist", "Reading", "newspaper", "myaccount.economist.com", ["economist", "经济学人"]),
        KnownService("Nintendo Switch Online", "Games", "gamecontroller", "accounts.nintendo.com", ["switch online", "nintendo"]),
        KnownService("PlayStation Plus", "Games", "gamecontroller", "www.playstation.com", ["ps plus", "psn"]),
        KnownService("Xbox Game Pass", "Games", "gamecontroller", "account.microsoft.com/services", ["game pass", "xgp", "xbox"]),
        KnownService("Apple One", "Membership", "square.stack", "one.apple.com"),
        KnownService("Amazon Prime", "Membership", "shippingbox", "www.amazon.com/prime", ["prime"]),
        KnownService("京东PLUS", "Membership", "shippingbox", "plus.jd.com", ["京东", "jd plus"]),
        KnownService("88VIP", "Membership", "shippingbox", "www.tmall.com"),
        KnownService("X Premium", "Membership", "bubble.left", "x.com/settings", ["twitter", "推特"]),
        KnownService("Telegram Premium", "Membership", "paperplane", "telegram.org", ["telegram"]),
        KnownService("Discord Nitro", "Membership", "bubble.left", "discord.com", ["discord", "nitro"]),
    ]

    /// The service a typed text starts with ("ChatGPT Plus" → ChatGPT, "Plus"), longest name first.
    public static func match(_ text: String) -> (service: KnownService, rest: String)? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var best: (service: KnownService, rest: String, length: Int)?
        for service in all {
            for name in [service.name] + service.aliases {
                guard let r = typed.range(of: name, options: [.anchored, .caseInsensitive, .widthInsensitive]) else { continue }
                // "Prime" must not match "Primer"; Chinese names run straight into the next word.
                if let next = typed[r.upperBound...].first, let last = name.last, last.isASCII, last.isLetter, next.isASCII, next.isLetter { continue }
                if name.count > best?.length ?? 0 { best = (service, TextScan.tidy(String(typed[r.upperBound...])), name.count) }
            }
        }
        return best.map { ($0.service, $0.rest) }
    }

    /// Services whose name or alias contains the text, names that start with it first.
    public static func suggestions(_ text: String, limit: Int = 6) -> [KnownService] {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        let hits = all.filter { s in ([s.name] + s.aliases).contains { $0.lowercased().contains(q) } }
        return Array((hits.filter { $0.name.lowercased().hasPrefix(q) } + hits.filter { !$0.name.lowercased().hasPrefix(q) }).prefix(limit))
    }
}
