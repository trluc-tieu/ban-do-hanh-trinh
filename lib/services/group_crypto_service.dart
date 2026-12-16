import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as enc;

/// End-to-End Encryption (E2EE) helper for Group Ride MQTT traffic.
///
/// Design:
/// - Room codes are hashed with SHA-256 before constructing MQTT topics so the
///   broker never sees the room code or human-readable topic metadata.
/// - Every payload (GPS coordinates, rider name, phone, SOS alerts) is encrypted
///   locally on-device with AES-256-CBC using a fresh random 16-byte IV and
///   authenticated with HMAC-SHA256 (Encrypt-then-MAC).
/// - Even on a public MQTT broker, the broker only routes opaque ciphertext and
///   cannot inspect or forge locations.
class GroupCryptoService {
  GroupCryptoService._();

  static const String _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  /// Length of every generated room code (unchanged since v1.2.0; joining requires exactly this).
  /// Note: 6 chars of a 32-symbol alphabet = 30 bits; the code is also the key material, so
  /// it must not shrink. Changing it would break interop with older app versions.
  static const int roomCodeLength = 6;

  /// Generates an easy-to-read 6-character room code (excludes ambiguous 0/O/1/I).
  static String generateRoomCode([Random? random]) {
    final rng = random ?? Random.secure();
    final buf = StringBuffer();
    for (int i = 0; i < roomCodeLength; i++) {
      buf.write(_alphabet[rng.nextInt(_alphabet.length)]);
    }
    return buf.toString();
  }

  /// Normalizes user-entered room codes (strips spaces/hyphens, uppercases).
  static String normalizeRoomCode(String raw) {
    return raw.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
  }

  /// Returns an opaque, broker-safe topic namespace derived from [roomCode].
  /// Example: `bdht/v1/9f86d081884c7d659a2f`
  static String deriveTopicNamespace(String roomCode) {
    final code = normalizeRoomCode(roomCode);
    final digest = sha256.convert(utf8.encode('bdht_topic_v1:$code')).toString();
    return 'bdht/v1/${digest.substring(0, 20)}';
  }

  static Uint8List _deriveAesKey(String normalizedCode) {
    final digest = sha256.convert(utf8.encode('bdht_aes256_enc_v1:$normalizedCode'));
    return Uint8List.fromList(digest.bytes);
  }

  static Uint8List _deriveMacKey(String normalizedCode) {
    final digest = sha256.convert(utf8.encode('bdht_hmac_auth_v1:$normalizedCode'));
    return Uint8List.fromList(digest.bytes);
  }

  /// Encrypts a JSON map into a compact authenticated wire string:
  /// `v1.<base64Url(iv)>.<base64Url(ciphertext)>.<base64Url(hmac)>`
  static String encryptJson(Map<String, dynamic> payload, String roomCode) {
    final code = normalizeRoomCode(roomCode);
    final key = enc.Key(_deriveAesKey(code));
    final iv = enc.IV.fromSecureRandom(16);
    final encrypter = enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));

    final plainJson = jsonEncode(payload);
    final encrypted = encrypter.encrypt(plainJson, iv: iv);

    final macInput = Uint8List(iv.bytes.length + encrypted.bytes.length)
      ..setAll(0, iv.bytes)
      ..setAll(iv.bytes.length, encrypted.bytes);
    final mac = Hmac(sha256, _deriveMacKey(code)).convert(macInput).bytes;

    return 'v1.${base64UrlEncode(iv.bytes)}.${base64UrlEncode(encrypted.bytes)}.${base64UrlEncode(mac)}';
  }

  /// Verifies HMAC-SHA256 and decrypts a wire payload back into a JSON map.
  /// Returns `null` if the payload is tampered, malformed, or encrypted with a different room code.
  static Map<String, dynamic>? decryptJson(String wirePayload, String roomCode) {
    try {
      final parts = wirePayload.trim().split('.');
      if (parts.length != 4 || parts[0] != 'v1') return null;

      final code = normalizeRoomCode(roomCode);
      final ivBytes = base64Url.decode(parts[1]);
      final cipherBytes = base64Url.decode(parts[2]);
      final providedMac = base64Url.decode(parts[3]);
      if (ivBytes.length != 16 || cipherBytes.isEmpty || providedMac.length != 32) {
        return null;
      }

      // Constant-time HMAC verification before decrypting (Encrypt-then-MAC)
      final macInput = Uint8List(ivBytes.length + cipherBytes.length)
        ..setAll(0, ivBytes)
        ..setAll(ivBytes.length, cipherBytes);
      final expectedMac = Hmac(sha256, _deriveMacKey(code)).convert(macInput).bytes;
      if (!_constantTimeEquals(providedMac, expectedMac)) {
        return null;
      }

      final key = enc.Key(_deriveAesKey(code));
      final encrypter = enc.Encrypter(enc.AES(key, mode: enc.AESMode.cbc));
      final plainText = encrypter.decrypt(enc.Encrypted(cipherBytes), iv: enc.IV(ivBytes));
      final decoded = jsonDecode(plainText);
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    int diff = 0;
    for (int i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
