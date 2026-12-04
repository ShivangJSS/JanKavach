class BeneficiaryModel {
  final int id;
  final String beneficiaryCode;
  final String name;
  final String? gender;
  final String? dob;
  final int? age;
  final String? mobile;
  final int? stateId;
  final String? stateName;
  final int? districtId;
  final String? districtName;
  final int? blockId;
  final String? blockName;
  final int? gramPanchayatId;
  final String? gramPanchayatName;
  final int? villageId;
  final String? villageName;
  final String? postOffice;
  final String? addressLine;
  final String? pincode;
  final String? areaType;
  final bool? sameAsPermanentAddress;
  final int? currentStateId;
  final String? currentStateName;
  final int? currentDistrictId;
  final String? currentDistrictName;
  final int? currentBlockId;
  final String? currentBlockName;
  final int? currentGramPanchayatId;
  final String? currentGramPanchayatName;
  final int? currentVillageId;
  final String? currentVillageName;
  final String? currentPostOffice;
  final String? currentAddressLine;
  final String? currentPincode;
  final String? currentAreaType;
  final String? recordStatus;
  final String? assessmentStatus;
  final String? registrationDate;
  final int journeyStage;
  final int applicationCount;

  const BeneficiaryModel({
    required this.id,
    required this.beneficiaryCode,
    required this.name,
    this.gender,
    this.dob,
    this.age,
    this.mobile,
    this.stateId,
    this.stateName,
    this.districtId,
    this.districtName,
    this.blockId,
    this.blockName,
    this.gramPanchayatId,
    this.gramPanchayatName,
    this.villageId,
    this.villageName,
    this.postOffice,
    this.addressLine,
    this.pincode,
    this.areaType,
    this.sameAsPermanentAddress,
    this.currentStateId,
    this.currentStateName,
    this.currentDistrictId,
    this.currentDistrictName,
    this.currentBlockId,
    this.currentBlockName,
    this.currentGramPanchayatId,
    this.currentGramPanchayatName,
    this.currentVillageId,
    this.currentVillageName,
    this.currentPostOffice,
    this.currentAddressLine,
    this.currentPincode,
    this.currentAreaType,
    this.recordStatus,
    this.assessmentStatus,
    this.registrationDate,
    this.journeyStage = 0,
    this.applicationCount = 0,
  });

  factory BeneficiaryModel.fromJson(Map<String, dynamic> json) {
    int? parseInt(dynamic value) {
      if (value == null) return null;
      if (value is num) return value.toInt();
      return int.tryParse(value.toString());
    }

    String? parseString(dynamic value) {
      if (value == null) return null;
      final result = value.toString().trim();
      return result.isEmpty ? null : result;
    }

    bool? parseNullableBool(dynamic value) {
      if (value == null) return null;
      if (value is bool) return value;
      if (value is num) return value != 0;
      final lower = value.toString().trim().toLowerCase();
      if (lower == 'true' || lower == '1' || lower == 'yes') return true;
      if (lower == 'false' || lower == '0' || lower == 'no') return false;
      return null;
    }

    final nestedCurrent = json['current_address_details'] is Map
        ? Map<String, dynamic>.from(json['current_address_details'] as Map)
        : const <String, dynamic>{};

    return BeneficiaryModel(
      id: parseInt(json['id']) ?? 0,
      beneficiaryCode:
          parseString(json['beneficiary_code']) ?? '',
      name: parseString(json['name']) ?? 'Unnamed beneficiary',
      gender: parseString(json['gender']),
      dob: parseString(json['dob']),
      age: parseInt(json['age']),
      mobile: parseString(json['mobile']),
      stateId: parseInt(json['state_id']),
      stateName: parseString(json['state_name']),
      districtId: parseInt(json['district_id']),
      districtName: parseString(json['district_name']),
      blockId: parseInt(json['block_id']),
      blockName: parseString(json['block_name']),
      gramPanchayatId: parseInt(json['gram_panchayat_id']),
      gramPanchayatName: parseString(json['gram_panchayat_name']),
      villageId: parseInt(json['village_id']),
      villageName: parseString(json['village_name']),
      postOffice: parseString(json['post_office']),
      addressLine: parseString(json['address_line']),
      pincode: parseString(json['pincode']),
      areaType: parseString(json['area_type']),
      sameAsPermanentAddress: parseNullableBool(
        json['same_as_permanent_address'] ?? nestedCurrent['same_as_permanent_address'],
      ),
      currentStateId: parseInt(json['current_state_id'] ?? nestedCurrent['state_id']),
      currentStateName: parseString(json['current_state_name'] ?? nestedCurrent['state_name']),
      currentDistrictId: parseInt(json['current_district_id'] ?? nestedCurrent['district_id']),
      currentDistrictName: parseString(json['current_district_name'] ?? nestedCurrent['district_name']),
      currentBlockId: parseInt(json['current_block_id'] ?? nestedCurrent['block_id']),
      currentBlockName: parseString(json['current_block_name'] ?? nestedCurrent['block_name']),
      currentGramPanchayatId: parseInt(
        json['current_gram_panchayat_id'] ?? nestedCurrent['gram_panchayat_id'],
      ),
      currentGramPanchayatName: parseString(
        json['current_gram_panchayat_name'] ?? nestedCurrent['gram_panchayat_name'],
      ),
      currentVillageId: parseInt(json['current_village_id'] ?? nestedCurrent['village_id']),
      currentVillageName: parseString(json['current_village_name'] ?? nestedCurrent['village_name']),
      currentPostOffice: parseString(json['current_post_office'] ?? nestedCurrent['post_office']),
      currentAddressLine: parseString(json['current_address_line'] ?? nestedCurrent['address_line']),
      currentPincode: parseString(json['current_pincode'] ?? nestedCurrent['pincode']),
      currentAreaType: parseString(json['current_area_type'] ?? nestedCurrent['area_type']),
      recordStatus: parseString(json['record_status']),
      assessmentStatus: parseString(json['assessment_status']),
      registrationDate: parseString(json['registration_date']),
      journeyStage: parseInt(json['journey_stage']) ?? 0,
      applicationCount: parseInt(json['application_count']) ?? 0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'beneficiary_code': beneficiaryCode,
      'name': name,
      'gender': gender,
      'dob': dob,
      'age': age,
      'mobile': mobile,
      'state_id': stateId,
      if (stateName != null) 'state_name': stateName,
      'district_id': districtId,
      if (districtName != null) 'district_name': districtName,
      'block_id': blockId,
      if (blockName != null) 'block_name': blockName,
      'gram_panchayat_id': gramPanchayatId,
      if (gramPanchayatName != null) 'gram_panchayat_name': gramPanchayatName,
      'village_id': villageId,
      'village_name': villageName,
      if (postOffice != null) 'post_office': postOffice,
      if (addressLine != null) 'address_line': addressLine,
      if (pincode != null) 'pincode': pincode,
      if (areaType != null) 'area_type': areaType,
      'same_as_permanent_address': sameAsPermanentAddress,
      'current_state_id': currentStateId,
      if (currentStateName != null) 'current_state_name': currentStateName,
      'current_district_id': currentDistrictId,
      if (currentDistrictName != null) 'current_district_name': currentDistrictName,
      'current_block_id': currentBlockId,
      if (currentBlockName != null) 'current_block_name': currentBlockName,
      'current_gram_panchayat_id': currentGramPanchayatId,
      if (currentGramPanchayatName != null)
        'current_gram_panchayat_name': currentGramPanchayatName,
      'current_village_id': currentVillageId,
      'current_village_name': currentVillageName,
      if (currentPostOffice != null) 'current_post_office': currentPostOffice,
      if (currentAddressLine != null) 'current_address_line': currentAddressLine,
      if (currentPincode != null) 'current_pincode': currentPincode,
      if (currentAreaType != null) 'current_area_type': currentAreaType,
      'record_status': recordStatus,
      'assessment_status': assessmentStatus,
      'registration_date': registrationDate,
      'journey_stage': journeyStage,
      'application_count': applicationCount,
    };
  }
}
