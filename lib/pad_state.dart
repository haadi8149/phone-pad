class PadButtons {
  static const int a = 1 << 0;
  static const int b = 1 << 1;
  static const int x = 1 << 2;
  static const int y = 1 << 3;
  static const int up = 1 << 4;
  static const int right = 1 << 5;
  static const int left = 1 << 6;
  static const int down = 1 << 7;
  static const int lt = 1 << 8;
  static const int lb = 1 << 9;
  static const int rb = 1 << 10;
  static const int rt = 1 << 11;
  static const int back = 1 << 12;
  static const int start = 1 << 13;
  static const int ls = 1 << 14;
  static const int rs = 1 << 15;
}

class PadFrame {
  int buttons = 0;
  double lx = 0;
  double ly = 0;
  double rx = 0;
  double ry = 0;
  double lt = 0;
  double rt = 0;

  Map<String, Object> toJson() => {
        'op': 'pad',
        'b': buttons,
        'lx': lx,
        'ly': ly,
        'rx': rx,
        'ry': ry,
        'lt': lt,
        'rt': rt,
      };
}
