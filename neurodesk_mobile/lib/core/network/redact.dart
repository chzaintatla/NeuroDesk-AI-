/// Request/response bodies are logged for debugging; secrets must never appear in those logs
/// (they end up in device logs and in pasted bug reports).
const _secretKeys = {'password', 'new_password', 'otp', 'code', 'token', 'access_token', 'reset_token', 'authorization'};

Object? redact(Object? data) {
  if (data is Map) {
    return {for (final e in data.entries) e.key: _secretKeys.contains(e.key.toString().toLowerCase()) ? '***' : redact(e.value)};
  }
  if (data is List) return data.map(redact).toList();
  return data;
}
