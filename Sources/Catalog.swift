import Foundation
import SQLite3

// Some Codex builds expose each chat as an AXButton with a title and no URL.
// Read only the local catalog fields needed to identify those buttons.
private final class MetadataDatabase {
    private var connection: OpaquePointer?

    init?(_ file: URL) {
        var opened: OpaquePointer?
        guard sqlite3_open_v2(file.path, &opened, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(opened)
            return nil
        }
        connection = opened
        sqlite3_busy_timeout(connection, 200)
    }

    deinit { sqlite3_close(connection) }

    func rows(_ sql: String, _ consume: ([String]) -> Void) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            consume((0..<sqlite3_column_count(statement)).map { column in
                sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
            })
        }
    }
}

private struct DesktopMetadata: Decodable {
    struct Project: Decodable { var name: String?; var rootPaths: [String]? }
    struct Assignment: Decodable { var projectId: String? }
    struct Titles: Decodable { var titles: [String: String]? }
    var projects: [String: Project]?
    var assignments: [String: Assignment]?
    var projectless: [String]?
    var titles: Titles?
    enum CodingKeys: String, CodingKey {
        case projects = "local-projects", assignments = "thread-project-assignments"
        case projectless = "projectless-thread-ids", titles = "thread-titles"
    }
}

func normalizedTitle(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ").precomposedStringWithCanonicalMapping
}

struct ChatCatalog {
    private var byProject: [String: [String: Set<String>]] = [:]
    private var withoutProject: [String: Set<String>] = [:]
    private var allTitles: [String: Set<String>] = [:]
    private(set) var titlesByKey: [String: Set<String>] = [:]
    private(set) var displayTitles: [String: String] = [:]

    static var directory: URL {
        ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    mutating func add(id: String, titles: [String], projects: Set<String>, isAttached: Bool = false) {
        guard let uuid = UUID(uuidString: id) else { return }
        let key = ChatIdentity.localKey(uuid)
        if let title = titles.map(normalizedTitle).first(where: { !$0.isEmpty && $0.count <= 600 }) {
            displayTitles[key] = title
        }
        for title in Set(titles.map(normalizedTitle)) where !title.isEmpty && title.count <= 600 {
            titlesByKey[key, default: []].insert(title)
            // Attached chats may inherit the parent's name. Keep their titles
            // for direct IDs, but only project rows can match a button by name.
            guard !isAttached else { continue }
            allTitles[title, default: []].insert(key)
            if projects.isEmpty { withoutProject[title, default: []].insert(key) }
            for project in projects { byProject[normalizedTitle(project), default: [:]][title, default: []].insert(key) }
        }
    }

    func match(project: String, labels: [String]) -> String? {
        let scoped = byProject[normalizedTitle(project)] ?? [:]
        func resolve(_ labels: [String]) -> Set<String> {
            var matches = Set<String>()
            for title in Set(labels.map(normalizedTitle)) {
                if let candidates = scoped[title] { matches.formUnion(candidates) }
                else if let candidates = withoutProject[title], candidates == allTitles[title] {
                    matches.formUnion(candidates)
                }
            }
            return matches
        }
        var matches = resolve(labels)
        if matches.isEmpty {
            // Some accessible names append status text after a separator.
            // Check exact title components; never substring-match a short title.
            let pieces = labels.flatMap { label -> [String] in
                var variants = [label]
                for prefix in ["Open chat: ", "Open chat ", "Open conversation: ", "Select chat: "] where label.hasPrefix(prefix) {
                    variants.append(String(label.dropFirst(prefix.count)))
                }
                return variants.flatMap { text in
                    [" · ", " • ", " — ", ", "].compactMap { separator in
                        text.range(of: separator).map { String(text[..<$0.lowerBound]) }
                    } + [text]
                }
            }
            matches = resolve(pieces)
        }
        return matches.count == 1 ? matches.first : nil
    }

    static func read(from directory: URL) -> ChatCatalog {
        var catalog = ChatCatalog()
        let decoder = JSONDecoder()
        let global = (try? Data(contentsOf: directory.appendingPathComponent(".codex-global-state.json")))
            .flatMap { try? decoder.decode(DesktopMetadata.self, from: $0) }
        var names: [String: Set<String>] = [:]
        var roots: [String: Set<String>] = [:]
        func addRoot(_ path: String, _ id: String) {
            guard path.hasPrefix("/") else { return }
            let root = URL(fileURLWithPath: path).standardizedFileURL
            roots[root.path, default: []].insert(id)
            if !root.lastPathComponent.isEmpty { names[id, default: []].insert(root.lastPathComponent) }
        }
        for (id, project) in global?.projects ?? [:] {
            if let name = project.name { names[id, default: []].insert(name) }
            for path in project.rootPaths ?? [] { addRoot(path, id) }
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let stateFile = files.filter { $0.lastPathComponent.range(of: #"^state_[0-9]+\.sqlite$"#,
                                                                  options: .regularExpression) != nil }
            .max { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let db = stateFile.flatMap(MetadataDatabase.init)
        db?.rows("SELECT id, name FROM projects") { names[$0[0], default: []].insert($0[1]) }
        db?.rows("SELECT project_id, path FROM project_roots") { addRoot($0[1], $0[0]) }
        let sortedRoots = roots.keys.sorted { $0.count > $1.count }
        let projectless = Set(global?.projectless ?? [])
        func projectNames(id: String, projectID: String, cwd: String) -> Set<String> {
            let assigned = global?.assignments?[id]?.projectId ?? projectID
            if !assigned.isEmpty, let labels = names[assigned] { return labels }
            if let root = sortedRoots.first(where: { cwd == $0 || cwd.hasPrefix($0 + "/") }) {
                return Set((roots[root] ?? []).flatMap { names[$0] ?? [] })
            }
            return []
        }
        struct IndexEntry: Decodable { let id: String; let thread_name: String }
        var indexTitles: [String: String] = [:]
        if let index = try? String(contentsOf: directory.appendingPathComponent("session_index.jsonl"), encoding: .utf8) {
            for line in index.split(separator: "\n") {
                if let entry = try? decoder.decode(IndexEntry.self, from: Data(line.utf8)) {
                    indexTitles[entry.id] = entry.thread_name
                }
            }
        }
        var columns = Set<String>()
        db?.rows("PRAGMA table_info(threads)") { columns.insert($0[1]) }
        let name = columns.contains("name") ? "name" : "''"
        let projectID = columns.contains("project_id") ? "project_id" : "''"
        let archived = columns.contains("archived") ? "archived" : "0"
        let parentID = columns.contains("attached_thread_parent_id") ? "attached_thread_parent_id" : "''"
        // Consume every known ID so the index fallback cannot reintroduce
        // archived or attached chats as standalone project rows.
        db?.rows("SELECT id, \(name), substr(title,1,601), cwd, \(projectID), \(archived), \(parentID) FROM threads") { row in
            let id = row[0], indexTitle = indexTitles.removeValue(forKey: id)
            guard row[5] == "0", !projectless.contains(id) else { return }
            let titles = [row[1], indexTitle ?? "", global?.titles?.titles?[id] ?? "", row[2]]
            catalog.add(id: id, titles: titles, projects: projectNames(id: id, projectID: row[4], cwd: row[3]),
                        isAttached: !row[6].isEmpty)
        }
        for (id, title) in indexTitles where !projectless.contains(id) {
            catalog.add(id: id, titles: [title], projects: projectNames(id: id, projectID: "", cwd: ""))
        }
        return catalog
    }
}
