import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../models/meeting.dart';

class DatabaseService {
  Database? _db;

  Future<Database> get database async {
    if (_db != null) return _db!;
    final dbDir = await getDatabasesPath();
    final path = p.join(dbDir, 'meetings.db');
    _db = await openDatabase(
      path,
      version: 4,
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE meetings (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            participants TEXT DEFAULT '',
            context_notes TEXT DEFAULT '',
            language_mode TEXT DEFAULT 'vi',
            duration_seconds INTEGER DEFAULT 0,
            status TEXT NOT NULL,
            audio_dir TEXT DEFAULT '',
            chunk_paths_json TEXT DEFAULT '[]',
            bookmarks_json TEXT DEFAULT '[]',
            transcript_text TEXT DEFAULT '',
            words_json TEXT DEFAULT '[]',
            speaker_segments_json TEXT DEFAULT '[]',
            speaker_names_json TEXT DEFAULT '{}',
            turn_overrides_json TEXT DEFAULT '{}',
            summary_markdown TEXT DEFAULT '',
            summary_model_used TEXT DEFAULT '',
            error_message TEXT
          )
        ''');
        await _createChatTable(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute(
            "ALTER TABLE meetings ADD COLUMN speaker_segments_json TEXT DEFAULT '[]'",
          );
          await db.execute(
            "ALTER TABLE meetings ADD COLUMN speaker_names_json TEXT DEFAULT '{}'",
          );
          await _createChatTable(db);
        }
        if (oldVersion < 3) {
          await db.execute(
            "ALTER TABLE meetings ADD COLUMN language_mode TEXT DEFAULT 'vi'",
          );
        }
        if (oldVersion < 4) {
          await db.execute(
            "ALTER TABLE meetings ADD COLUMN turn_overrides_json TEXT DEFAULT '{}'",
          );
          await db.execute(
            "ALTER TABLE meetings ADD COLUMN summary_model_used TEXT DEFAULT ''",
          );
        }
      },
    );
    return _db!;
  }

  Future<void> _createChatTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS meeting_chat_messages (
        id TEXT PRIMARY KEY,
        meeting_id TEXT NOT NULL,
        role TEXT NOT NULL,
        content TEXT NOT NULL,
        created_at INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_chat_meeting_id
      ON meeting_chat_messages (meeting_id, created_at)
    ''');
  }

  Future<List<Meeting>> listMeetings() async {
    final db = await database;
    final rows = await db.query('meetings', orderBy: 'created_at DESC');
    return rows.map(Meeting.fromDbMap).toList();
  }

  Future<Meeting?> getMeeting(String id) async {
    final db = await database;
    final rows = await db.query('meetings', where: 'id = ?', whereArgs: [id]);
    if (rows.isEmpty) return null;
    return Meeting.fromDbMap(rows.first);
  }

  Future<void> upsertMeeting(Meeting meeting) async {
    final db = await database;
    await db.insert(
      'meetings',
      meeting.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteMeeting(String id) async {
    final db = await database;
    await db.delete('meeting_chat_messages', where: 'meeting_id = ?', whereArgs: [id]);
    await db.delete('meetings', where: 'id = ?', whereArgs: [id]);
  }

  // --- Meeting Q&A Chat persistence ---

  Future<List<MeetingChatMessage>> listChatMessages(String meetingId) async {
    final db = await database;
    final rows = await db.query(
      'meeting_chat_messages',
      where: 'meeting_id = ?',
      whereArgs: [meetingId],
      orderBy: 'created_at ASC',
    );
    return rows.map(MeetingChatMessage.fromDbMap).toList();
  }

  Future<void> insertChatMessage(MeetingChatMessage message) async {
    final db = await database;
    await db.insert(
      'meeting_chat_messages',
      message.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> clearChatMessages(String meetingId) async {
    final db = await database;
    await db.delete(
      'meeting_chat_messages',
      where: 'meeting_id = ?',
      whereArgs: [meetingId],
    );
  }
}
