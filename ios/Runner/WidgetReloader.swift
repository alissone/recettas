import Flutter
import WidgetKit

/// "recettas/widget": lets Dart ask the "Tarefas" widget (TodoWidget
/// extension) to refetch, after a sync changed the list. See
/// lib/services/widget_service.dart.
enum WidgetReloader {
  /// Retained for the life of the app: the messenger only keeps a weak
  /// handle on the channel's connection.
  private static var channel: FlutterMethodChannel?

  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "recettas/widget", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "reload":
        WidgetCenter.shared.reloadAllTimelines()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
  }
}
