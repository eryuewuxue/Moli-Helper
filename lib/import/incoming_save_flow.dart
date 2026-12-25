import 'package:flutter/services.dart';

/// Events from the mandatory save-first flow for third-party VIEW / SEND.
///
/// MainActivity opens the system save dialog (SAF ACTION_CREATE_DOCUMENT)
/// before importing a book opened by another app. The user chooses the
/// destination in their own storage; immediately after saving, persisted
/// read access is taken for that document and the saved file is handed
/// to the normal referenced-document importer. Nothing is copied into an
/// app-private library. Cancellation, failed writes, and a location that
/// cannot be authorized for long-term reading are reported here and in
/// the native UI; none of those outcomes imports a book.
enum IncomingSaveEventKind { saved, cancelled, failed }

class IncomingSaveEvent {
  const IncomingSaveEvent(this.kind, this.name, [this.message]);

  final IncomingSaveEventKind kind;

  /// Display name of the book file involved.
  final String name;
  final String? message;
}

class IncomingSaveFlow {
  const IncomingSaveFlow._();

  static const _channel = MethodChannel('com.moli.reader/incoming_save');

  /// Registers the event listener. Safe on platforms without the
  /// native channel (events simply never arrive). This is a separate
  /// channel from `incoming_files` so registering here can never
  /// clobber the pending-files handler.
  static void listen(void Function(IncomingSaveEvent event) onEvent) {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'saveEvent') return null;
      final args = call.arguments;
      if (args is! Map) return null;
      final kind = switch (args['kind']) {
        'saved' => IncomingSaveEventKind.saved,
        'cancelled' => IncomingSaveEventKind.cancelled,
        _ => IncomingSaveEventKind.failed,
      };
      onEvent(
        IncomingSaveEvent(
          kind,
          args['name'] as String? ?? '',
          args['message'] as String?,
        ),
      );
      return true;
    });
  }
}
