import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' as ffi;

/// Saved Delivery Partner credentials scoped to a `(business_id, location_id)`
/// pair so subsequent visits to the Delivery tab can silently validate the
/// partner session against the backend without re-typing phone & password.
class SavedDeliveryPartnerCredentials {
  final String businessId;
  final int locationId;
  final String phone;
  final String password;
  final String? token;
  final Map<String, dynamic>? partner;
  final DateTime updatedAt;

  const SavedDeliveryPartnerCredentials({
    required this.businessId,
    required this.locationId,
    required this.phone,
    required this.password,
    this.token,
    this.partner,
    required this.updatedAt,
  });
}

/// Persistent SQLite store for Delivery Partner credentials with per-install
/// keyed SHA-256 stream encryption and random per-row IV so passwords are
/// never written to SQLite in plaintext.
class DeliveryPartnerSqlite {
  DeliveryPartnerSqlite._();
  static final DeliveryPartnerSqlite instance = DeliveryPartnerSqlite._();

  static const String _fileName = 'delivery_partner_auth.db';
  static const int _schemaVersion = 1;
  static const String _secretPrefKey = 'dp_cred_secret_v1';

  Database? _db;
  bool _opened = false;
  final Map<String, Map<String, dynamic>> _memoryRows = {};

  @visibleForTesting
  static String? directoryOverride;

  String _memKey(String businessId, int locationId) =>
      '${businessId.trim()}::$locationId';

  @visibleForTesting
  void resetForTest() {
    _memoryRows.clear();
    _db = null;
    _opened = false;
  }

  @visibleForTesting
  Future<void> closeForTest() async {
    await _db?.close();
    _db = null;
    _opened = false;
    _memoryRows.clear();
  }

  Future<void> open() async {
    if (_opened) return;
    _opened = true;

    // Automatically use in-memory storage in unit/widget tests unless an
    // explicit temp directory override is configured.
    if (Platform.environment.containsKey('FLUTTER_TEST') &&
        directoryOverride == null) {
      return;
    }

    try {
      final factory = _databaseFactory();
      if (factory == null) return;

      final String directory;
      if (directoryOverride != null) {
        directory = directoryOverride!;
      } else {
        directory = (await getApplicationSupportDirectory()).path;
      }
      final path = p.join(directory, _fileName);

      _db = await factory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: _schemaVersion,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE IF NOT EXISTS delivery_partner_credentials (
                business_id   TEXT    NOT NULL,
                location_id   INTEGER NOT NULL,
                phone         TEXT    NOT NULL,
                password_enc  TEXT    NOT NULL,
                partner_json  TEXT,
                token         TEXT,
                updated_at    TEXT    NOT NULL,
                PRIMARY KEY (business_id, location_id)
              )
            ''');
          },
        ),
      );
    } catch (e) {
      _db = null;
      debugPrint('DeliveryPartnerSqlite open error (using memory fallback): $e');
    }
  }

  static ffi.DatabaseFactory? _databaseFactory() {
    if (Platform.isAndroid || Platform.isIOS) return databaseFactory;
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      ffi.sqfliteFfiInit();
      return ffi.databaseFactoryFfi;
    }
    return null;
  }

  Future<Uint8List> _getOrCreateSecret() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_secretPrefKey);
    if (existing != null && existing.isNotEmpty) {
      try {
        final decoded = base64Decode(existing);
        if (decoded.length >= 32) return decoded;
      } catch (_) {}
    }
    final rng = Random.secure();
    final bytes = Uint8List.fromList(List.generate(32, (_) => rng.nextInt(256)));
    await prefs.setString(_secretPrefKey, base64Encode(bytes));
    return bytes;
  }

  Uint8List _xorWithKeyStream(
    Uint8List input,
    Uint8List secret,
    Uint8List iv,
  ) {
    final out = Uint8List(input.length);
    var offset = 0;
    var counter = 0;
    while (offset < input.length) {
      final counterBytes = Uint8List(4)
        ..buffer.asByteData().setUint32(0, counter, Endian.big);
      final block = sha256.convert([
        ...secret,
        ...iv,
        ...counterBytes,
      ]).bytes;
      for (var i = 0; i < block.length && offset < input.length; i++, offset++) {
        out[offset] = input[offset] ^ block[i];
      }
      counter++;
    }
    return out;
  }

  Future<String> _encrypt(String plaintext) async {
    final secret = await _getOrCreateSecret();
    final rng = Random.secure();
    final iv = Uint8List.fromList(List.generate(16, (_) => rng.nextInt(256)));
    final data = Uint8List.fromList(utf8.encode(plaintext));
    final cipher = _xorWithKeyStream(data, secret, iv);
    return 'v1:${base64Encode(iv)}:${base64Encode(cipher)}';
  }

  Future<String?> _decrypt(String encoded) async {
    final parts = encoded.split(':');
    if (parts.length != 3 || parts[0] != 'v1') return null;
    try {
      final secret = await _getOrCreateSecret();
      final iv = base64Decode(parts[1]);
      final cipher = base64Decode(parts[2]);
      final plainBytes = _xorWithKeyStream(cipher, secret, iv);
      return utf8.decode(plainBytes);
    } catch (_) {
      return null;
    }
  }

  /// Stores encrypted Delivery Partner credentials for `(businessId, locationId)`.
  Future<void> saveCredentials({
    required String businessId,
    required int locationId,
    required String phone,
    required String password,
    String? token,
    Map<String, dynamic>? partner,
  }) async {
    final biz = businessId.trim();
    if (biz.isEmpty || locationId <= 0) return;

    await open();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final passwordEnc = await _encrypt(password.trim());
    final partnerJson = partner != null ? jsonEncode(partner) : null;
    final row = <String, dynamic>{
      'business_id': biz,
      'location_id': locationId,
      'phone': phone.trim(),
      'password_enc': passwordEnc,
      'partner_json': partnerJson,
      'token': token,
      'updated_at': nowIso,
    };

    final db = _db;
    if (db != null) {
      await db.insert(
        'delivery_partner_credentials',
        row,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return;
    }
    _memoryRows[_memKey(biz, locationId)] = row;
  }

  /// Updates the active session token & profile while retaining the encrypted
  /// phone/password row.
  Future<void> updateSession({
    required String businessId,
    required int locationId,
    required String token,
    Map<String, dynamic>? partner,
  }) async {
    final biz = businessId.trim();
    if (biz.isEmpty || locationId <= 0) return;

    await open();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final partnerJson = partner != null ? jsonEncode(partner) : null;
    final db = _db;
    if (db != null) {
      await db.update(
        'delivery_partner_credentials',
        {
          'token': token,
          'partner_json': ?partnerJson,
          'updated_at': nowIso,
        },
        where: 'business_id = ? AND location_id = ?',
        whereArgs: [biz, locationId],
      );
      return;
    }
    final mem = _memoryRows[_memKey(biz, locationId)];
    if (mem != null) {
      mem['token'] = token;
      if (partnerJson != null) mem['partner_json'] = partnerJson;
      mem['updated_at'] = nowIso;
    }
  }

  /// Retrieves saved credentials (decrypted in memory only) for the given branch.
  Future<SavedDeliveryPartnerCredentials?> getSavedCredentials({
    required String businessId,
    required int locationId,
  }) async {
    final biz = businessId.trim();
    if (biz.isEmpty || locationId <= 0) return null;

    await open();
    Map<String, dynamic>? row;
    final db = _db;
    if (db != null) {
      final rows = await db.query(
        'delivery_partner_credentials',
        where: 'business_id = ? AND location_id = ?',
        whereArgs: [biz, locationId],
        limit: 1,
      );
      if (rows.isNotEmpty) row = Map<String, dynamic>.from(rows.first);
    } else {
      row = _memoryRows[_memKey(biz, locationId)];
    }

    if (row == null) return null;
    final phone = row['phone']?.toString().trim() ?? '';
    final passwordEnc = row['password_enc']?.toString() ?? '';
    if (phone.isEmpty || passwordEnc.isEmpty) return null;

    final password = await _decrypt(passwordEnc);
    if (password == null || password.isEmpty) return null;

    Map<String, dynamic>? partner;
    final rawPartner = row['partner_json']?.toString();
    if (rawPartner != null && rawPartner.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawPartner);
        if (decoded is Map) {
          partner = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }

    return SavedDeliveryPartnerCredentials(
      businessId: biz,
      locationId: locationId,
      phone: phone,
      password: password,
      token: row['token']?.toString(),
      partner: partner,
      updatedAt: DateTime.tryParse(row['updated_at']?.toString() ?? '') ??
          DateTime.now(),
    );
  }

  /// Removes saved Delivery Partner credentials for `(businessId, locationId)`
  /// (called on Logout or when the backend invalidates stored credentials).
  Future<void> clearCredentials({
    required String businessId,
    required int locationId,
  }) async {
    final biz = businessId.trim();
    if (biz.isEmpty || locationId <= 0) return;

    await open();
    final db = _db;
    if (db != null) {
      await db.delete(
        'delivery_partner_credentials',
        where: 'business_id = ? AND location_id = ?',
        whereArgs: [biz, locationId],
      );
      return;
    }
    _memoryRows.remove(_memKey(biz, locationId));
  }
}
