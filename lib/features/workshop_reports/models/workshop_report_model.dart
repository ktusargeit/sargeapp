import 'package:cloud_firestore/cloud_firestore.dart';

class WorkshopReport {
  final String id;
  final String userId;
  final String userName;
  final String teamId;
  final String teamName;
  final String workshop;
  final String dateKey; // YYYY-MM-DD
  final String dateDisplay; // DD.MM.YYYY
  final String entryTime; // HH:mm
  final String exitTime; // HH:mm
  final String rawNotes;
  final String correctedNotes;
  final String pdfFileName;
  final String? driveFileId;
  final String? driveFileUrl;
  final String driveStatus; // 'uploaded' | 'pending_config' | 'error'
  final String? driveError;
  final List<String> photoUrls;
  final DateTime? createdAt;

  const WorkshopReport({
    required this.id,
    required this.userId,
    required this.userName,
    required this.teamId,
    required this.teamName,
    required this.workshop,
    required this.dateKey,
    required this.dateDisplay,
    required this.entryTime,
    required this.exitTime,
    required this.rawNotes,
    required this.correctedNotes,
    required this.pdfFileName,
    this.driveFileId,
    this.driveFileUrl,
    this.driveStatus = 'pending_config',
    this.driveError,
    this.photoUrls = const [],
    this.createdAt,
  });

  factory WorkshopReport.fromDoc(DocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data() ?? {};
    final rawPhotos = data['photoUrls'];
    final photos = rawPhotos is List
        ? rawPhotos.whereType<String>().where((e) => e.isNotEmpty).toList()
        : const <String>[];
    return WorkshopReport(
      id: doc.id,
      userId: data['userId'] as String? ?? '',
      userName: data['userName'] as String? ?? '',
      teamId: data['teamId'] as String? ?? '',
      teamName: data['teamName'] as String? ?? '',
      workshop: data['workshop'] as String? ?? '',
      dateKey: data['dateKey'] as String? ?? '',
      dateDisplay: data['dateDisplay'] as String? ?? '',
      entryTime: data['entryTime'] as String? ?? '',
      exitTime: data['exitTime'] as String? ?? '',
      rawNotes: data['rawNotes'] as String? ?? '',
      correctedNotes: data['correctedNotes'] as String? ?? '',
      pdfFileName: data['pdfFileName'] as String? ?? '',
      driveFileId: data['driveFileId'] as String?,
      driveFileUrl: data['driveFileUrl'] as String?,
      driveStatus: data['driveStatus'] as String? ?? 'pending_config',
      driveError: data['driveError'] as String?,
      photoUrls: photos,
      createdAt: (data['createdAt'] as Timestamp?)?.toDate(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'userId': userId,
      'userName': userName,
      'teamId': teamId,
      'teamName': teamName,
      'workshop': workshop,
      'dateKey': dateKey,
      'dateDisplay': dateDisplay,
      'entryTime': entryTime,
      'exitTime': exitTime,
      'rawNotes': rawNotes,
      'correctedNotes': correctedNotes,
      'pdfFileName': pdfFileName,
      'driveFileId': driveFileId,
      'driveFileUrl': driveFileUrl,
      'driveStatus': driveStatus,
      'driveError': driveError,
      'photoUrls': photoUrls,
      'createdAt': FieldValue.serverTimestamp(),
    };
  }
}
