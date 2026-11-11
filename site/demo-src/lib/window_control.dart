// Demo na webie: nie ma okna systemowego do sterowania.
class WindowGrowth {
  final double added;
  final double shift;
  const WindowGrowth(this.added, this.shift);
  static const none = WindowGrowth(0, 0);
}

class WindowControl {
  static Future<WindowGrowth> grow(double by, double devicePixelRatio) async => const WindowGrowth(0, 0);
  static Future<void> shrink(WindowGrowth g, double devicePixelRatio) async {}
  static Future<void> focus() async {}
  static void allowForeground(int pid) {}
  static Future<void> setTitle(String title) async {}
}
