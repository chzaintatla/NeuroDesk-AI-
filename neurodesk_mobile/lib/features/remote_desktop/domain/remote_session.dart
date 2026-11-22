import 'package:neurodesk/features/remote_desktop/domain/remote_device.dart';

enum RemotePhase { connecting, awaitingApproval, active, reconnecting, ended, error }

enum ControlMode { manual, ai, collaborative }

/// How one finger works on the screen.
enum PointerMode { mouse, touchpad, scroll, pan }

/// What /api/remote/connect returns. The token lives in memory only.
class RemoteTicket {
  const RemoteTicket({required this.sessionId, required this.token, required this.wsPath, required this.code, required this.device, required this.iceServers});

  factory RemoteTicket.fromJson(Map<String, dynamic> j) => RemoteTicket(
        sessionId: j['session_id'] as String,
        token: j['session_token'] as String,
        wsPath: j['ws_path'] as String,
        code: '${j['code']}',
        device: RemoteDevice.fromJson((j['device'] as Map).cast<String, dynamic>()),
        iceServers: [for (final s in (j['ice_servers'] as List? ?? const [])) (s as Map).cast<String, dynamic>()],
      );

  final String sessionId;
  final String token;
  final String wsPath;
  final String code;
  final RemoteDevice device;
  final List<Map<String, dynamic>> iceServers;
}

class PendingConfirmation {
  const PendingConfirmation({required this.id, required this.reason, required this.window, required this.expires});

  final String id;
  final String reason;
  final String window;
  final DateTime expires;
}

class AgentTask {
  const AgentTask({required this.id, required this.title, this.status = '', this.action = '', this.step, this.total, this.error});

  factory AgentTask.fromJson(Map<String, dynamic> j) => AgentTask(
        id: '${j['id']}',
        title: '${j['title'] ?? j['label'] ?? ''}',
        status: '${j['status'] ?? ''}',
        action: '${j['action'] ?? ''}',
        step: (j['step'] as num?)?.toInt(),
        total: (j['total'] as num?)?.toInt(),
        error: j['error'] as String?,
      );

  final String id;
  final String title;
  final String status;
  final String action;
  final int? step;
  final int? total;
  final String? error;

  /// The server knows the task and its history; the PC knows the step it is on right now.
  AgentTask live(AgentTask? pc) => pc == null
      ? this
      : AgentTask(
          id: id,
          title: title,
          status: pc.status.isEmpty ? status : pc.status,
          action: pc.action.isEmpty ? action : pc.action,
          step: (pc.step ?? 0) > 0 ? pc.step : step,
          total: (pc.total ?? 0) > 0 ? pc.total : total,
          error: error,
        );

  double? get progress => step != null && total != null && total! > 0 ? (step! / total!).clamp(0.0, 1.0) : null;
}

class RemoteSession {
  const RemoteSession({
    this.phase = RemotePhase.connecting,
    this.device,
    this.code = '',
    this.message,
    this.platform = '',
    this.limitations = const [],
    this.monitors = const [],
    this.monitor = 0,
    this.width = 0,
    this.height = 0,
    this.mode = ControlMode.collaborative,
    this.paused = false,
    this.pauseReason,
    this.working = false,
    this.agentError,
    this.tasks = const [],
    this.activeWindow = '',
    this.activeApp = '',
    this.secureScreen = false,
    this.video = false,
    this.videoTrouble = false,
    this.fps = 0,
    this.rttMs,
    this.network = 'unknown',
    this.quality = 'auto',
    this.codec = '',
    this.pointer = PointerMode.mouse,
    this.dragLock = false,
    this.confirmations = const [],
  });

  final RemotePhase phase;
  final RemoteDevice? device;
  final String code;

  /// Why it ended or failed.
  final String? message;
  final String platform;
  final List<String> limitations;
  final List<RemoteMonitor> monitors;
  final int monitor;

  /// The PC's resolution.
  final int width;
  final int height;
  final ControlMode mode;
  final bool paused;
  final String? pauseReason;
  final bool working;
  final String? agentError;
  final List<AgentTask> tasks;
  final String activeWindow;
  final String activeApp;
  final bool secureScreen;
  final bool video;
  final bool videoTrouble;
  final int fps;
  final int? rttMs;
  final String network;
  final String quality;
  final String codec;
  final PointerMode pointer;
  final bool dragLock;
  final List<PendingConfirmation> confirmations;

  bool get over => phase == RemotePhase.ended || phase == RemotePhase.error;
  bool get controllable => phase == RemotePhase.active || (phase == RemotePhase.reconnecting && video);

  /// The AI alone drives: the user's input would be refused, so it is not sent.
  bool get aiHasControl => mode == ControlMode.ai && !paused;
  double get aspect => width > 0 && height > 0 ? width / height : 16 / 9;

  /// good | fair | poor | unknown: the worse of the delay measured here and the loss measured on the PC.
  String get connectionQuality {
    if (network == 'poor' || (rttMs ?? 0) > 500) return 'poor';
    if (network == 'fair' || (rttMs ?? 0) > 200) return 'fair';
    return network == 'good' || rttMs != null ? 'good' : 'unknown';
  }

  RemoteSession copyWith({
    RemotePhase? phase,
    RemoteDevice? device,
    String? code,
    Object? message = _keep,
    String? platform,
    List<String>? limitations,
    List<RemoteMonitor>? monitors,
    int? monitor,
    int? width,
    int? height,
    ControlMode? mode,
    bool? paused,
    Object? pauseReason = _keep,
    bool? working,
    Object? agentError = _keep,
    List<AgentTask>? tasks,
    String? activeWindow,
    String? activeApp,
    bool? secureScreen,
    bool? video,
    bool? videoTrouble,
    int? fps,
    int? rttMs,
    String? network,
    String? quality,
    String? codec,
    PointerMode? pointer,
    bool? dragLock,
    List<PendingConfirmation>? confirmations,
  }) =>
      RemoteSession(
        phase: phase ?? this.phase,
        device: device ?? this.device,
        code: code ?? this.code,
        message: identical(message, _keep) ? this.message : message as String?,
        platform: platform ?? this.platform,
        limitations: limitations ?? this.limitations,
        monitors: monitors ?? this.monitors,
        monitor: monitor ?? this.monitor,
        width: width ?? this.width,
        height: height ?? this.height,
        mode: mode ?? this.mode,
        paused: paused ?? this.paused,
        pauseReason: identical(pauseReason, _keep) ? this.pauseReason : pauseReason as String?,
        working: working ?? this.working,
        agentError: identical(agentError, _keep) ? this.agentError : agentError as String?,
        tasks: tasks ?? this.tasks,
        activeWindow: activeWindow ?? this.activeWindow,
        activeApp: activeApp ?? this.activeApp,
        secureScreen: secureScreen ?? this.secureScreen,
        video: video ?? this.video,
        videoTrouble: videoTrouble ?? this.videoTrouble,
        fps: fps ?? this.fps,
        rttMs: rttMs ?? this.rttMs,
        network: network ?? this.network,
        quality: quality ?? this.quality,
        codec: codec ?? this.codec,
        pointer: pointer ?? this.pointer,
        dragLock: dragLock ?? this.dragLock,
        confirmations: confirmations ?? this.confirmations,
      );

  static const _keep = Object();
}
