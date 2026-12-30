import 'package:flutter_test/flutter_test.dart';
import 'package:speech_text_meeting/models/meeting.dart';

void main() {
  test('alignWordsToSpeakers merges consecutive words per speaker', () {
    const words = [
      TranscriptWord(text: 'Xin', start: 0.1, end: 0.3),
      TranscriptWord(text: 'chào', start: 0.35, end: 0.6),
      TranscriptWord(text: 'Hello', start: 1.2, end: 1.5),
      TranscriptWord(text: 'everyone.', start: 1.55, end: 2.0),
    ];
    const segments = [
      SpeakerSegment(start: 0.0, end: 0.8, speakerId: 'speaker_0'),
      SpeakerSegment(start: 1.0, end: 2.2, speakerId: 'speaker_1'),
    ];

    final turns = alignWordsToSpeakers(words, segments);
    expect(turns.length, 2);
    expect(turns[0].speakerId, 'speaker_0');
    expect(turns[0].text, 'Xin chào');
    expect(turns[1].speakerId, 'speaker_1');
    expect(turns[1].text, 'Hello everyone.');
  });
}
