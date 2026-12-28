/// Fork: how much louder the player makes voices than music and effects.
///
/// Films with a center channel (5.1, 7.1) keep nearly all dialogue there, so
/// only that channel is raised. Stereo has no such channel: what is the same
/// on both sides (where voices sit) is raised instead, which also catches some
/// of the music. It works on decoded audio, so passthrough is off meanwhile.
enum DialogueBoost {
  off(0),
  low(3.5),
  medium(7),
  high(10.5);

  const DialogueBoost(this.gainDb);

  /// Gain in the middle of the speech range. The curve is wide but not flat,
  /// so voices end up about 3, 6 and 9 dB louder.
  final double gainDb;
}
