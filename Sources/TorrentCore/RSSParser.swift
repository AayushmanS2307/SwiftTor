import Foundation

public struct RSSFeedItem: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let link: String
    public let publishedAt: Date?

    public init(id: String, title: String, link: String, publishedAt: Date? = nil) {
        self.id = id
        self.title = title
        self.link = link
        self.publishedAt = publishedAt
    }
}

public struct RSSRule: Sendable, Codable, Equatable, Identifiable {
    public let id: UUID
    public var name: String
    public var feedURL: URL
    public var includeRegex: String
    public var excludeRegex: String
    public var category: String
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        feedURL: URL,
        includeRegex: String = ".*",
        excludeRegex: String = "",
        category: String = "General",
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.feedURL = feedURL
        self.includeRegex = includeRegex
        self.excludeRegex = excludeRegex
        self.category = category
        self.isEnabled = isEnabled
    }

    public func matches(title: String) -> Bool {
        guard isEnabled else { return false }
        if !includeRegex.isEmpty {
            guard let regex = try? NSRegularExpression(pattern: includeRegex, options: [.caseInsensitive]) else {
                return false
            }
            let range = NSRange(title.startIndex..<title.endIndex, in: title)
            if regex.firstMatch(in: title, range: range) == nil { return false }
        }
        if !excludeRegex.isEmpty {
            guard let exRegex = try? NSRegularExpression(pattern: excludeRegex, options: [.caseInsensitive]) else {
                return false // Fail closed on malformed exclude regex so unwanted releases are not auto-downloaded
            }
            let range = NSRange(title.startIndex..<title.endIndex, in: title)
            if exRegex.firstMatch(in: title, range: range) != nil { return false }
        }
        return true
    }
}

/// Pure-Foundation RSS 2.0 / Atom XML feed parser for auto-downloading torrents/magnets.
public final class RSSFeedParser: NSObject, XMLParserDelegate, @unchecked Sendable {
    private var items: [RSSFeedItem] = []
    private var inItem = false
    private var currentElement = ""
    private var titleBuf = ""
    private var linkBuf = ""
    private var guidBuf = ""
    private var enclosureURL = ""

    public func parse(data: Data) -> [RSSFeedItem] {
        items = []
        inItem = false
        currentElement = ""
        titleBuf = ""
        linkBuf = ""
        guidBuf = ""
        enclosureURL = ""
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.delegate = self
        parser.parse()
        return items
    }

    public func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let lower = elementName.lowercased()
        currentElement = lower
        if lower == "item" || lower == "entry" {
            inItem = true
            titleBuf = ""
            linkBuf = ""
            guidBuf = ""
            enclosureURL = ""
        } else if inItem && lower == "enclosure", let url = attributeDict["url"] {
            enclosureURL = url
        } else if inItem && lower == "link", let href = attributeDict["href"], linkBuf.isEmpty {
            linkBuf = href
        }
    }

    public func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inItem else { return }
        switch currentElement {
        case "title": titleBuf += string
        case "link": linkBuf += string
        case "guid", "id": guidBuf += string
        default: break
        }
    }

    public func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard inItem, let string = String(data: CDATABlock, encoding: .utf8) else { return }
        switch currentElement {
        case "title": titleBuf += string
        case "link": linkBuf += string
        case "guid", "id": guidBuf += string
        default: break
        }
    }

    public func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let lower = elementName.lowercased()
        if lower == "item" || lower == "entry" {
            let link = (enclosureURL.isEmpty ? linkBuf : enclosureURL).trimmingCharacters(in: .whitespacesAndNewlines)
            let title = titleBuf.trimmingCharacters(in: .whitespacesAndNewlines)
            let guid = guidBuf.trimmingCharacters(in: .whitespacesAndNewlines)
            if !link.isEmpty {
                items.append(RSSFeedItem(id: guid.isEmpty ? link : guid, title: title, link: link))
            }
            inItem = false
        }
        currentElement = ""
    }
}
