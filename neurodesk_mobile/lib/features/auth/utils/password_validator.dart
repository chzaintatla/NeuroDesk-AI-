// Matches backend: ^(?=.*[a-z])(?=.*[A-Z])(?=.*\d)(?=.*[@$!%*?&])[A-Za-z\d@$!%*?&]{8,}$
final RegExp passwordRegExp = RegExp(
  r'^(?=.*[a-z])(?=.*[A-Z])(?=.*\d)(?=.*[@$!%*?&])[A-Za-z\d@$!%*?&]{8,}$',
);

final RegExp emailRegExp = RegExp(
  r'^[a-zA-Z0-9_.+-]+@[a-zA-Z0-9-]+\.[a-zA-Z0-9-.]+$',
);

String passwordValidationMessage(String password) {
  if (password.length < 8) {
    return 'Password must be at least 8 characters long.';
  }
  if (!RegExp(r'[a-z]').hasMatch(password)) {
    return 'Password must include at least one lowercase letter.';
  }
  if (!RegExp(r'[A-Z]').hasMatch(password)) {
    return 'Password must include at least one uppercase letter.';
  }
  if (!RegExp(r'\d').hasMatch(password)) {
    return 'Password must include at least one digit.';
  }
  if (!RegExp(r'[@$!%*?&]').hasMatch(password)) {
    return 'Password must include at least one special character from @\$!%*?&.';
  }
  if (!passwordRegExp.hasMatch(password)) {
    return 'Password can only contain letters, digits, and special characters @\$!%*?&.';
  }
  return '';
}

bool isPasswordValid(String password) {
  return passwordValidationMessage(password).isEmpty;
}
