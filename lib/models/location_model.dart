import 'dart:convert';

/// Represents a physical branch / store location belonging to a business.
class LocationModel {
  final int id;
  final String businessId;
  final String name;
  final String locationCode;
  final String? phone;
  final String? email;
  final String? address;
  final bool isDefault;
  final String status;

  const LocationModel({
    required this.id,
    required this.businessId,
    required this.name,
    this.locationCode = '',
    this.phone,
    this.email,
    this.address,
    this.isDefault = false,
    this.status = 'Active',
  });

  bool get isActive => status.toLowerCase() == 'active';

  String get displayLabel =>
      locationCode.isNotEmpty ? '$name ($locationCode)' : name;

  static int _parseInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }

  static bool _parseBool(dynamic value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    final lower = (value?.toString() ?? '').trim().toLowerCase();
    return lower == 'true' || lower == '1' || lower == 'yes';
  }

  factory LocationModel.fromJson(Map<String, dynamic> json) {
    return LocationModel(
      id: _parseInt(json['id']),
      businessId: json['business_id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      locationCode: json['location_code']?.toString() ?? '',
      phone: json['phone']?.toString(),
      email: json['email']?.toString(),
      address: json['address']?.toString(),
      isDefault: _parseBool(json['is_default']),
      status: json['status']?.toString() ?? 'Active',
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'business_id': businessId,
        'name': name,
        'location_code': locationCode,
        'phone': phone,
        'email': email,
        'address': address,
        'is_default': isDefault,
        'status': status,
      };

  String toJsonString() => jsonEncode(toJson());

  factory LocationModel.fromJsonString(String raw) {
    return LocationModel.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LocationModel &&
          runtimeType == other.runtimeType &&
          id == other.id;

  @override
  int get hashCode => id.hashCode;
}
