import AppIntents
import SwiftUI
import WidgetKit

// "Tarefas": the first open todos of Afazeres on the Home Screen and the
// Lock Screen.
//
// The widget can't read the app's SQLite cache or its Supabase session:
// both would need an App Group or Keychain Sharing, which a free personal
// team can't enable. So it asks the server itself, through the
// widget_todos RPC (migrations/060_widget_tokens.sql), with the per-account
// code the app shows under Afazeres > ⋮ > Widget and the user pastes into
// the widget's settings. The app nudges it to refetch after every sync
// (WidgetService.reload -> AppDelegate).

// MARK: - Configuration

struct TodoWidgetIntent: WidgetConfigurationIntent {
  static var title: LocalizedStringResource = "Tarefas"
  static var description = IntentDescription(
    "Cole o código de Afazeres > ⋮ > Widget no app Recettas.")

  @Parameter(title: "Código")
  var code: String?

  // "@daily" routines tend to fill the top of the list (they're pinned
  // for the day), so they stay out unless asked for.
  @Parameter(title: "Mostrar eventos", default: false)
  var showEvents: Bool

  init() {}
}

// MARK: - Data

struct TodoItem: Codable, Hashable {
  let id: String
  let title: String
  let today: Bool
}

enum TodoSource {
  static let baseURL = "https://jixjuabvprbyupmaqtma.supabase.co"
  // The public anon key, same as lib/main.dart: it only gets through RLS
  // and widget_todos, which wants a valid code.
  static let anonKey =
    "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImppeGp1YWJ2cHJieXVwbWFxdG1hIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODE2NTE1MDgsImV4cCI6MjA5NzIyNzUwOH0.RSCK1BMUSA_6M3THDOVnJQzP9RpcPspCL75R7UcBnbk"

  enum Failure: Error { case badCode, server }

  static func fetch(code: String) async throws -> [TodoItem] {
    var request = URLRequest(
      url: URL(string: "\(baseURL)/rest/v1/rpc/widget_todos")!)
    request.httpMethod = "POST"
    request.timeoutInterval = 15
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(anonKey, forHTTPHeaderField: "apikey")
    request.setValue("Bearer \(anonKey)", forHTTPHeaderField: "Authorization")
    request.httpBody = try JSONSerialization.data(withJSONObject: [
      "p_token": code,
      "p_today": todayKey(),
      "p_limit": 30,
    ])
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    // A code that isn't a uuid at all comes back as 400 (invalid input
    // syntax); a well-formed but unknown one as an empty list.
    if status == 400 { throw Failure.badCode }
    guard (200..<300).contains(status) else { throw Failure.server }
    return try JSONDecoder().decode([TodoItem].self, from: data)
  }

  /// The phone's local date, which is what "@today" pins are kept by.
  static func todayKey(_ date: Date = Date()) -> String {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: date)
  }

  // The last good answer, per code, in the extension's own defaults (it
  // can't share the app's), so a failed fetch shows that instead of
  // nothing.
  private static func cacheKey(_ code: String) -> String { "todos.\(code)" }

  static func cached(code: String) -> [TodoItem]? {
    guard let data = UserDefaults.standard.data(forKey: cacheKey(code))
    else { return nil }
    return try? JSONDecoder().decode([TodoItem].self, from: data)
  }

  static func store(_ items: [TodoItem], code: String) {
    if let data = try? JSONEncoder().encode(items) {
      UserDefaults.standard.set(data, forKey: cacheKey(code))
    }
  }
}

/// One line of the todo's text, the way the app labels a card in a hurry
/// (TodoCard.summary): no front matter, events by their title, moves as
/// "from → to", markdown checkboxes and a closing "." left out.
enum TodoText {
  static func isEvent(_ raw: String) -> Bool {
    frontMatter(raw).meta["type"] == "event"
  }

  static func summary(_ raw: String) -> String {
    let (meta, body) = frontMatter(raw)
    if meta["type"] == "move" {
      let from = meta["from"] ?? "", to = meta["to"] ?? ""
      return "\(from.isEmpty ? "?" : from) → \(to.isEmpty ? "?" : to)"
    }
    var line = firstLine(body)
    if meta["type"] == "event" {
      if let title = meta["title"], !title.isEmpty { line = hideFinalDot(title) }
      if let start = meta["start"], !start.isEmpty { line = "\(start) \(line)" }
    }
    return line
  }

  /// Front matter (TodoCard.parse) and the markdown body after it.
  static func frontMatter(_ raw: String) -> (meta: [String: String], body: String) {
    let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
    var meta: [String: String] = [:]
    var body = text
    if text.hasPrefix("---\n") {
      let lines = text.components(separatedBy: "\n")
      if let close = lines.dropFirst().firstIndex(of: "---") {
        for line in lines[1..<close] {
          guard let colon = line.firstIndex(of: ":") else { continue }
          let key = line[..<colon].trimmingCharacters(in: .whitespaces)
          var value = line[line.index(after: colon)...]
            .trimmingCharacters(in: .whitespaces)
          if value.count >= 2, value.first == "\"", value.last == "\"" {
            value = String(value.dropFirst().dropLast())
          }
          meta[key] = value
        }
        body = lines[(close + 1)...].joined(separator: "\n")
      }
    }
    return (meta, body)
  }

  private static func firstLine(_ body: String) -> String {
    let first = body.components(separatedBy: "\n")
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty } ?? ""
    var line = first
    for prefix in ["- [ ] ", "- [x] ", "- ", "* ", "# ", "## ", "### "]
    where line.hasPrefix(prefix) {
      line = String(line.dropFirst(prefix.count))
      break
    }
    return hideFinalDot(line)
  }

  static func hideFinalDot(_ text: String) -> String {
    let t = text.trimmingCharacters(in: .whitespaces)
    guard t.hasSuffix("."), !t.hasSuffix("..") else { return text }
    return String(t.dropLast())
  }

  /// "!" to "!!!!" at the end of the text (TodoCard.urgency).
  static func urgency(_ text: String) -> Int {
    var t = text.trimmingCharacters(in: .whitespaces)
    if t.hasSuffix(".") { t = String(t.dropLast()).trimmingCharacters(in: .whitespaces) }
    let n = t.reversed().prefix { $0 == "!" }.count
    return min(n, 4)
  }
}

// MARK: - Timeline

struct TodoEntry: TimelineEntry {
  enum State { case ok, noCode, badCode, offline }

  let date: Date
  let items: [TodoItem]
  let state: State
}

struct TodoProvider: AppIntentTimelineProvider {
  static let sample = [
    TodoItem(id: "1", title: "Pagar boleto!!", today: true),
    TodoItem(id: "2", title: "Comprar leite", today: false),
    TodoItem(id: "3", title: "Ligar para o dentista", today: false),
    TodoItem(id: "4", title: "Levar o carregador", today: false),
  ]

  func placeholder(in context: Context) -> TodoEntry {
    TodoEntry(date: Date(), items: Self.sample, state: .ok)
  }

  func snapshot(for configuration: TodoWidgetIntent, in context: Context)
    async -> TodoEntry
  {
    if context.isPreview { return placeholder(in: context) }
    return await entry(for: configuration)
  }

  func timeline(for configuration: TodoWidgetIntent, in context: Context)
    async -> Timeline<TodoEntry>
  {
    let entry = await entry(for: configuration)
    // The app reloads us after each sync; this only catches changes made
    // elsewhere (the other phone, the web) and the "@today" pins that
    // expire at midnight.
    let midnight = Calendar.current.startOfDay(
      for: Date().addingTimeInterval(86_400))
    let next = min(Date().addingTimeInterval(15 * 60), midnight)
    return Timeline(entries: [entry], policy: .after(next))
  }

  private func entry(for configuration: TodoWidgetIntent) async -> TodoEntry {
    let code = (configuration.code ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    guard !code.isEmpty else {
      return TodoEntry(date: Date(), items: [], state: .noCode)
    }
    do {
      let items = try await TodoSource.fetch(code: code)
      TodoSource.store(items, code: code)
      return TodoEntry(
        date: Date(), items: filter(items, configuration), state: .ok)
    } catch TodoSource.Failure.badCode {
      return TodoEntry(date: Date(), items: [], state: .badCode)
    } catch {
      return TodoEntry(
        date: Date(),
        items: filter(TodoSource.cached(code: code) ?? [], configuration),
        state: .offline)
    }
  }

  private func filter(_ items: [TodoItem], _ configuration: TodoWidgetIntent)
    -> [TodoItem]
  {
    configuration.showEvents
      ? items : items.filter { !TodoText.isEvent($0.title) }
  }
}

// MARK: - Views

extension Color {
  // Color.widgetAccent (Google Calendar's blue, to sit next to its widget, as
  // does WidgetBackground) is generated by Xcode from the WidgetAccent asset.
  static let urgentRed = Color(red: 0.86, green: 0.24, blue: 0.2)
}

struct TodoWidgetView: View {
  @Environment(\.widgetFamily) private var family
  let entry: TodoEntry

  var body: some View {
    switch family {
    case .accessoryInline: inline
    case .accessoryRectangular: rectangular
    case .accessoryCircular: circular
    default: home
    }
  }

  // MARK: Home Screen

  private static let headerHeight: CGFloat = 16
  private static let headerGap: CGFloat = 8
  private static let rowHeight: CGFloat = 16
  private static let rowGap: CGFloat = 4

  /// Whole rows that fit under the header. Widget heights vary by phone, and
  /// one row too many pushes the header out past the rounded corners.
  private static func rowsThatFit(_ height: CGFloat) -> Int {
    let free = height - headerHeight - headerGap
    return max(1, Int((free + rowGap) / (rowHeight + rowGap)))
  }

  private var home: some View {
    GeometryReader { geo in
      homeContent(rowLimit: Self.rowsThatFit(geo.size.height))
    }
  }

  private func homeContent(rowLimit: Int) -> some View {
    VStack(alignment: .leading, spacing: Self.headerGap) {
      HStack(spacing: 4) {
        Text("Tarefas")
          .font(.system(size: 13, weight: .bold, design: .rounded))
          .foregroundStyle(Color.widgetAccent)
        Spacer(minLength: 0)
        if entry.state == .offline {
          Image(systemName: "wifi.slash")
            .font(.system(size: 9))
            .foregroundStyle(.secondary)
        }
        if entry.state == .ok || entry.state == .offline {
          Text("\(entry.items.count)")
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
        }
      }
      .frame(height: Self.headerHeight)

      if let message {
        Text(message)
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
      } else {
        rows(limit: rowLimit, font: 12.5)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  // No "+N" line for the rest: the header already has the total.
  private func rows(limit: Int, font: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: Self.rowGap) {
      ForEach(Array(entry.items.prefix(limit)), id: \.id) { item in
        row(item, font: font)
          .frame(height: Self.rowHeight)
      }
    }
  }

  private func row(_ item: TodoItem, font: CGFloat) -> some View {
    let text = TodoText.summary(item.title)
    let urgency = TodoText.urgency(text)
    return HStack(alignment: .firstTextBaseline, spacing: 6) {
      Image(systemName: item.today ? "pin.fill" : "circle")
        .font(.system(size: font - 4, weight: .semibold))
        .foregroundStyle(item.today ? Color.widgetAccent : .secondary)
      Text(text)
        .font(.system(size: font, weight: item.today ? .semibold : .regular))
        .foregroundStyle(urgency >= 2 ? Color.urgentRed : .primary)
        .lineLimit(1)
    }
  }

  private var message: String? {
    switch entry.state {
    case .noCode:
      return "Toque e segure > Editar widget e cole o código de Afazeres > ⋮ > Widget."
    case .badCode:
      return "Código inválido. Copie de novo em Afazeres > ⋮ > Widget."
    case .offline where entry.items.isEmpty:
      return "Sem conexão."
    case .ok where entry.items.isEmpty:
      return "Nada pendente."
    default:
      return nil
    }
  }

  // MARK: Lock Screen

  private var rectangular: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let message {
        Text(message).font(.system(size: 11))
      } else {
        ForEach(Array(entry.items.prefix(4)), id: \.id) { item in
          HStack(alignment: .firstTextBaseline, spacing: 3) {
            Image(systemName: item.today ? "pin.fill" : "circle")
              .font(.system(size: 7, weight: .bold))
            Text(TodoText.summary(item.title))
              .font(.system(size: 12, weight: item.today ? .semibold : .regular))
              .lineLimit(1)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  @ViewBuilder
  private var inline: some View {
    if let first = entry.items.first {
      Label(TodoText.summary(first.title), systemImage: "checklist")
    } else {
      Label("Nada pendente", systemImage: "checklist")
    }
  }

  private var circular: some View {
    ZStack {
      AccessoryWidgetBackground()
      VStack(spacing: 0) {
        Image(systemName: "checklist").font(.system(size: 11))
        Text("\(entry.items.count)")
          .font(.system(size: 17, weight: .bold, design: .rounded))
      }
    }
  }
}

// MARK: - Widget

struct TodoWidget: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(
      kind: "RecettasTodos", intent: TodoWidgetIntent.self,
      provider: TodoProvider()
    ) { entry in
      TodoWidgetView(entry: entry)
        .containerBackground(for: .widget) {
          Color("WidgetBackground")
        }
    }
    .configurationDisplayName("Tarefas")
    .description("As primeiras tarefas de Afazeres; as fixadas com @hoje primeiro.")
    .supportedFamilies([
      .systemSmall, .systemMedium, .systemLarge,
      .accessoryRectangular, .accessoryInline, .accessoryCircular,
    ])
  }
}

@main
struct TodoWidgetBundle: WidgetBundle {
  var body: some Widget {
    TodoWidget()
  }
}
