class BeneficiaryMemberModel {
  final int? id; // Server ID
  final int? localId; // SQLite local ID
  final int beneficiaryId;
  final String name;
  final String? relation;
  final String? gender;
  final String? dob;
  final int? age;
  final String? educationLevel;
  final String? occupation;
  final bool isDisabled;
  final bool isStudent;
  final String? remarks;
  final String? createdAt;
  final String syncState; // 'synced', 'pending_insert', 'pending_update', 'pending_delete'

  const BeneficiaryMemberModel({
    this.id,
    this.localId,
    required this.beneficiaryId,
    required this.name,
    this.relation,
    this.gender,
    this.dob,
    this.age,
    this.educationLevel,
    this.occupation,
    this.isDisabled = false,
    this.isStudent = false,
    this.remarks,
    this.createdAt,
    this.syncState = 'synced',
  });

  /// Helper to derive age from date of birth
  static int? calculateAgeFromDob(String? dobStr, [int? fallbackAge]) {
    if (dobStr != null && dobStr.trim().isNotEmpty) {
      try {
        final birthDate = DateTime.parse(dobStr.trim());
        final today = DateTime.now();
        int years = today.year - birthDate.year;
        if (today.month < birthDate.month ||
            (today.month == birthDate.month && today.day < birthDate.day)) {
          years--;
        }
        return years >= 0 ? years : 0;
      } catch (_) {}
    }
    return fallbackAge;
  }

  factory BeneficiaryMemberModel.fromJson(Map<String, dynamic> json) {
    final rawDob = json['dob']?.toString();
    final rawAge = json['age'] is num
        ? (json['age'] as num).toInt()
        : int.tryParse(json['age']?.toString() ?? '');

    final resolvedAge = calculateAgeFromDob(rawDob, rawAge);

    return BeneficiaryMemberModel(
      id: (json['id'] as num?)?.toInt(),
      localId: (json['local_id'] as num?)?.toInt(),
      beneficiaryId: (json['beneficiary_id'] as num?)?.toInt() ?? 0,
      name: json['name']?.toString() ?? '',
      relation: json['relation']?.toString(),
      gender: json['gender']?.toString(),
      dob: rawDob,
      age: resolvedAge,
      educationLevel: json['education_level']?.toString(),
      occupation: json['occupation']?.toString(),
      isDisabled: json['is_disabled'] == 1 ||
          json['is_disabled'] == true ||
          json['is_disabled']?.toString().toLowerCase() == 'true',
      isStudent: json['is_student'] == 1 ||
          json['is_student'] == true ||
          json['is_student']?.toString().toLowerCase() == 'true',
      remarks: json['remarks']?.toString(),
      createdAt: json['created_at']?.toString(),
      syncState: json['sync_state']?.toString() ?? 'synced',
    );
  }

  Map<String, dynamic> toJson({bool forApi = true}) {
    final map = <String, dynamic>{
      'name': name,
      if (relation != null) 'relation': relation,
      if (gender != null) 'gender': gender,
      if (dob != null) 'dob': dob,
      if (age != null) 'age': age,
      if (educationLevel != null) 'education_level': educationLevel,
      if (occupation != null) 'occupation': occupation,
      'is_disabled': isDisabled ? 1 : 0,
      'is_student': isStudent ? 1 : 0,
      if (remarks != null) 'remarks': remarks,
    };

    if (!forApi) {
      if (id != null) map['id'] = id;
      if (localId != null) map['local_id'] = localId;
      map['beneficiary_id'] = beneficiaryId;
      if (createdAt != null) map['created_at'] = createdAt;
      map['sync_state'] = syncState;
    }

    return map;
  }

  BeneficiaryMemberModel copyWith({
    int? id,
    int? localId,
    int? beneficiaryId,
    String? name,
    String? relation,
    String? gender,
    String? dob,
    int? age,
    String? educationLevel,
    String? occupation,
    bool? isDisabled,
    bool? isStudent,
    String? remarks,
    String? createdAt,
    String? syncState,
  }) {
    return BeneficiaryMemberModel(
      id: id ?? this.id,
      localId: localId ?? this.localId,
      beneficiaryId: beneficiaryId ?? this.beneficiaryId,
      name: name ?? this.name,
      relation: relation ?? this.relation,
      gender: gender ?? this.gender,
      dob: dob ?? this.dob,
      age: age ?? this.age,
      educationLevel: educationLevel ?? this.educationLevel,
      occupation: occupation ?? this.occupation,
      isDisabled: isDisabled ?? this.isDisabled,
      isStudent: isStudent ?? this.isStudent,
      remarks: remarks ?? this.remarks,
      createdAt: createdAt ?? this.createdAt,
      syncState: syncState ?? this.syncState,
    );
  }
}
