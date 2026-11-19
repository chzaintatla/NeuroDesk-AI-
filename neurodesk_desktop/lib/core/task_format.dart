// Small helpers for showing tasks the server sent (the PC app only shows them; tasks are started from the phone).

/// The server sends UTC times without a zone marker.
DateTime parseServerTime(String? s) {
  if (s == null || s.isEmpty) return DateTime.now();
  return (DateTime.tryParse(s.endsWith('Z') ? s : '${s}Z') ?? DateTime.now()).toLocal();
}

String taskStatusLabel(String status) {
  switch (status.toLowerCase()) {
    case 'interrupted':
      return 'Interrupted';
    case 'completed':
      return 'Completed';
    case 'failed':
      return 'Failed';
    case 'cancelled':
      return 'Cancelled';
    case 'denied':
      return 'Denied';
    case 'running':
      return 'Running';
    case 'queued':
      return 'Queued';
    case 'pending':
      return 'Pending';
    case 'awaiting_permission':
      return 'Waiting for approval';
    case 'waiting_for_device':
      return 'Waiting for PC';
    case 'clarification_needed':
      return 'Needs your answer';
    default:
      return status.isEmpty ? status : status[0].toUpperCase() + status.substring(1);
  }
}
