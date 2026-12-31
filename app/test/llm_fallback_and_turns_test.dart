import 'package:flutter_test/flutter_test.dart';
import 'package:speech_text_meeting/models/meeting.dart';

void main() {
  test('segmentWordsIntoMessageTurns splits by silence pause and paragraph break', () {
    const words = [
      TranscriptWord(text: 'Chào', start: 0.1, end: 0.3),
      TranscriptWord(text: 'mọi', start: 0.35, end: 0.5),
      TranscriptWord(text: 'người.', start: 0.55, end: 0.8),
      // 2.0s pause -> new bubble & alternate speaker
      TranscriptWord(text: 'Chào', start: 2.8, end: 3.0),
      TranscriptWord(text: 'anh', start: 3.05, end: 3.2),
      TranscriptWord(text: 'Minh.', start: 3.25, end: 3.5),
    ];

    final turns = segmentWordsIntoMessageTurns(words);
    expect(turns.length, 2);
    expect(turns[0].speakerId, 'speaker_0');
    expect(turns[0].text, 'Chào mọi người.');
    expect(turns[1].speakerId, 'speaker_1');
    expect(turns[1].text, 'Chào anh Minh.');
  });

  test('Meeting.turns applies per-turn speaker overrides and formats LLM transcript', () {
    final meeting = Meeting(
      id: 'm1',
      title: 'Test',
      createdAt: DateTime(2026, 12, 31),
      words: const [
        TranscriptWord(text: 'Xin', start: 0.0, end: 0.3),
        TranscriptWord(text: 'chào.', start: 0.35, end: 0.6),
        TranscriptWord(text: 'Ok', start: 3.0, end: 3.2),
        TranscriptWord(text: 'luôn.', start: 3.25, end: 3.5),
      ],
      speakerNames: const {'speaker_0': 'Anh Minh', 'speaker_2': 'Chị Lan'},
      turnSpeakerOverrides: const {1: 'speaker_2'},
    );

    final turns = meeting.turns;
    expect(turns.length, 2);
    expect(turns[1].speakerId, 'speaker_2');
    expect(meeting.formattedTranscriptForLlm, contains('Anh Minh: Xin chào.'));
    expect(meeting.formattedTranscriptForLlm, contains('Chị Lan: Ok luôn.'));
  });

  test('LlmSettings resolves fallback chain and Cloudflare effectiveBaseUrl', () {
    const gemini = LlmProviderProfile(
      id: 'p1',
      preset: LlmProviderPreset.gemini,
      name: 'Gemini',
      apiKey: 'AIzaTest',
      model: 'gemini-3.5-flash-lite',
      baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
    );
    const cf = LlmProviderProfile(
      id: 'p2',
      preset: LlmProviderPreset.cloudflare,
      name: 'Cloudflare',
      apiKey: 'cf-token',
      model: '@cf/meta/llama-3.3-70b-instruct-fp8-fast',
      baseUrl: 'https://api.cloudflare.com/client/v4/accounts/{account_id}/ai/v1',
      accountId: 'acc123',
    );
    const disabled = LlmProviderProfile(
      id: 'p3',
      preset: LlmProviderPreset.groq,
      name: 'Groq',
      apiKey: 'gsk_test',
      model: 'llama-3.3-70b-versatile',
      baseUrl: 'https://api.groq.com/openai/v1',
      enabled: false,
    );

    expect(cf.isConfigured, isTrue);
    expect(
      cf.effectiveBaseUrl,
      'https://api.cloudflare.com/client/v4/accounts/acc123/ai/v1',
    );

    const settings = LlmSettings(profiles: [gemini, cf, disabled]);
    final autoChain = settings.resolveChain();
    expect(autoChain.map((p) => p.id).toList(), ['p1', 'p2']);

    final cfFirst = settings.resolveChain(overrideProfileId: 'p2');
    expect(cfFirst.map((p) => p.id).toList(), ['p2', 'p1']);
  });
}
