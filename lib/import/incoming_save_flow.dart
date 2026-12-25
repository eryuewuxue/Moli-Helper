import 'package:flutter/services.dart';

/// Events from the native third-party save flow (1.0.5).
///
/// Legacy: since 1.1.0 the Android side no longer starts
/// ACTION_CREATE_DOCUMENT (that path bypassed the import permission
/// prompt and was removed). The channel and listener stay so existing
/// screen wiring keeps compiling; no events are emitted any more.
///
/// When a file opened/shared from another app cannot be copied into
/// private storage directly (the provider refuses, the grant is gone),
/// MainActivity pops the system save dialog (SAF ACTION_CREATE_DOCUMENT)
/// so the user picks where a copy goes; on success the saved copy is
/// fed back through the normal pending-incoming import queue, so the
/// book imports automatically with no further steps. Cancellation and
/// failure are toasted natively and also reported here for any UI that
/// wants to react (library screen wiring).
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
