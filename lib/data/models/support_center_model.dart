class SupportCenterModel {
  final String mobileNumber;
  final String email;
  final String? updatedAt;

  const SupportCenterModel({
    required this.mobileNumber,
    required this.email,
    this.updatedAt,
  });

  bool get hasMobile => mobileNumber.trim().isNotEmpty;
  bool get hasEmail => email.trim().isNotEmpty;
  bool get hasValidMobile => isValidMobile(mobileNumber);
  bool get hasValidEmail => isValidEmail(email);
  bool get hasAnyContact => hasMobile || hasEmail;
  bool get hasAnyValidContact => hasValidMobile || hasValidEmail;

  /// Normalizes display mobile number into a dialable `tel:` target
  /// keeping digits and an optional leading `+`.
  String get dialableNumber {
    final trimmed = mobileNumber.trim();
    if (trimmed.isEmpty) return '';
    final hasLeadingPlus = trimmed.startsWith('+');
    final digitsOnly = trimmed.replaceAll(RegExp(r'\D'), '');
    if (digitsOnly.isEmpty) return '';
    return hasLeadingPlus ? '+$digitsOnly' : digitsOnly;
  }

  static String normalizeMobile(dynamic raw) {
    if (raw == null) return '';
    final str = raw.toString().trim().replaceAll(RegExp(r'\s+'), ' ');
    if (str.isEmpty || str.toLowerCase() == 'null') return '';
    return str;
  }

  static String normalizeEmail(dynamic raw) {
    if (raw == null) return '';
    final str = raw.toString().trim();
    if (str.isEmpty || str.toLowerCase() == 'null') return '';
    return str;
  }

  static bool isValidMobile(String value) {
    final normalized = normalizeMobile(value);
    if (normalized.isEmpty || normalized.length > 25) return false;
    if (!RegExp(r'^\+?[0-9][0-9\s\-()]*[0-9]$').hasMatch(normalized)) {
      return false;
    }
    final digitsCount = normalized.replaceAll(RegExp(r'\D'), '').length;
    return digitsCount >= 6 && digitsCount <= 15;
  }

  static bool isValidEmail(String value) {
    final normalized = normalizeEmail(value);
    if (normalized.isEmpty || normalized.length > 190) return false;
    return RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(normalized);
  }

  factory SupportCenterModel.fromJson(Map<String, dynamic> json) {
    final dynamic nested = json['data'];
    final Map<String, dynamic> payload = nested is Map
        ? Map<String, dynamic>.from(nested)
        : json;

    final rawMobile = normalizeMobile(payload['mobile_number']);
    final rawEmail = normalizeEmail(payload['email']);
    final rawUpdatedAt = payload['updated_at']?.toString().trim();

    return SupportCenterModel(
      mobileNumber: isValidMobile(rawMobile) ? rawMobile : '',
      email: isValidEmail(rawEmail) ? rawEmail : '',
      updatedAt: (rawUpdatedAt != null &&
              rawUpdatedAt.isNotEmpty &&
              rawUpdatedAt.toLowerCase() != 'null')
          ? rawUpdatedAt
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'mobile_number': mobileNumber,
      'email': email,
      if (updatedAt != null) 'updated_at': updatedAt,
    };
  }

  SupportCenterModel copyWith({
    String? mobileNumber,
    String? email,
    String? updatedAt,
  }) {
    return SupportCenterModel(
      mobileNumber: mobileNumber ?? this.mobileNumber,
      email: email ?? this.email,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is SupportCenterModel &&
        other.mobileNumber == mobileNumber &&
        other.email == email &&
        other.updatedAt == updatedAt;
  }

  @override
  int get hashCode => Object.hash(mobileNumber, email, updatedAt);
}
