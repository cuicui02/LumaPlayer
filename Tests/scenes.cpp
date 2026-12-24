#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
using namespace std;
struct C {
  float r, g, b;
  C operator+(C v) const { return {r + v.r, g + v.g, b + v.b}; }
  C operator*(float a) const { return {r * a, g * a, b * a}; }
};
float clip(float v) { return clamp(v, 0.f, 1.f); }
C mix(C a, C b, float t) {
  t = clip(t);
  return a * (1 - t) + b * t;
}
float grain(int x) {
  unsigned v = x;
  v = (v ^ 61) ^ (v >> 16);
  v *= 9;
  v ^= v >> 4;
  v *= 0x27d4eb2d;
  v ^= v >> 15;
  return v / 4294967295.f;
}
float noise(float x) {
  int i = floor(x);
  float f = x - i;
  return (grain(i) * (1 - f) + grain(i + 1) * f);
}
constexpr int W = 1280, H = 720;
C sky[H][W], land[H][W];
unsigned char buf[H][W][3];
void put(int r, int c, C a) {
  auto p = buf[r][c];
  p[0] = clamp(a.r, 0.f, 255.f);
  p[1] = clamp(a.g, 0.f, 255.f);
  p[2] = clamp(a.b, 0.f, 255.f);
}
int main(int argc, char **argv) {
  int mode = atoi(argv[1]);
  float sx = mode == 2 ? .62 : .72, sy = mode == 1 ? .37 : .395;
  int horizon = H * .67;
  C upper[] = {{14, 22, 58}, {4, 15, 43}, {33, 14, 59}},
    lower[] = {{250, 131, 87}, {47, 193, 193}, {229, 81, 130}},
    light[] = {{255, 225, 143}, {189, 255, 251}, {255, 173, 124}};
  C fog = lower[mode], sun = light[mode], ink = upper[mode];
  for (int r = 0; r < H; r++)
    for (int c = 0; c < W; c++) {
      float x = float(c) / W, y = float(r) / H, dx = (x - sx) * 16 / 9,
            dy = y - sy, d = hypot(dx, dy), dist = hypot(dx * .55, dy * .8);
      C a = mix(ink, fog, pow(clip(y / .68), 1.4f));
      a = a + sun * (.56 * exp(-dist * 5) + .24 * exp(-dist * 13));
      float cloud = noise(x * 4 + y * 23) * .42 + noise(x * 12 + y * 37) * .22 +
                    noise(x * 31 + y * 107) * .1;
      a = a + sun * (max(0.f, cloud - .38f) * .38f);
      if (mode == 1) {
        float k = .15 + .105 * sin(7 * x + .65) + .06 * sin(x * 14);
        float b = exp(-abs(y - k) * 11) *
                  (.45 + .18 * sin(x * 48) + noise(x * 180) * .23);
        a = a + C{32, 185, 118} * b;
      }
      float star = grain(r * W + c);
      if (star > .9988 && y < .43)
        a = a + C{215, 233, 255} * ((star - .9988f) * 760 * (1 - y * 1.7));
      if (d < (mode == 1 ? .041 : .087))
        a = mix(sun, {255, 255, 245}, clip(.74 - dy * 4));
      sky[r][c] = a;
    }
  for (int c = 0; c < W; c++) {
    float x = float(c) / W;
    for (int layer = 0; layer < 7; layer++) {
      float s = layer * 173.3f + x;
      float p = 0;
      for (int k = 1; k <= 256; k *= 2)
        p += (noise(s * 3 * k) - .5) * .24 / pow(k, mode == 2 ? 1.6 : .83);
      float steep = abs(x - sx);
      float top = .54f + layer * .028f + p - steep * (.25 + .43 * layer / 7);
      if (layer > 3)
        top += .13 * exp(-steep * 8);
      int y0 = top * H;
      C col = mix(fog, ink, min(1.f, .38f + .103f * layer)) +
              sun * (exp(-steep * 7) * (.4f - .056 * layer));
      for (int r = max(0, y0); r < horizon; r++) {
        float diff = float(r - y0) / H;
        C a = col + fog * (clip(diff * 8) * (.23 - .032 * layer));
        if (mode != 2 && layer <= 2 && top < .4 &&
            diff < .025 * noise(s * 80) + (.4 - top) * .16)
          a = mix(a, sun, .27);
        sky[r][c] = a;
      }
    }
    for (int r = 0; r < horizon; r++)
      land[r][c] = sky[r][c];
  }
  for (int frame = 0; frame < 240; frame++) {
    double t = frame * 6.283185307 / 240;
    for (int y = 0; y < H; y++) {
      if (y < horizon) {
        for (int x = 0; x < W; x++) {
          C a = land[y][x];
          if (y < 240 && grain(y * W + x) > .9988)
            a = a * (.88 + .12 * sin(t + 21 * grain(x)));
          put(y, x, a);
        }
        continue;
      }
      float v = float(y - horizon) / (H - horizon);
      float phase = grain(y) * 25;
      float off = sin(t * 2 + phase) * 2 + 6 * grain(y);
      float crest = (1 + sin(t * 3 + phase)) * .5;
      for (int x = 0; x < W; x++) {
        float u = float(x) / W;
        float w =
            sin(u * 60 + t * 2 + phase) + .5 * sin(u * 120 - t * 3 + phase);
        int py =
            clamp(int(horizon - 1 - v * H * .39 + v * (off * 9 + w * 24 - 23)),
                  0, horizon - 1);
        int px = clamp(int(x + v * (w * 19 + off)), 0, W - 1);
        C a = mix(sky[py][px], ink, .33 + .5 * v);
        float dx = (u - sx + .022 * w) / (.015 + .075 * v);
        a = a + sun * ((.14 + .8 * crest) * exp(-dx * dx) * (.9 - .56 * v));
        a = a + fog * ((.09 + .05 * w) * crest);
        float edge = abs(u - .58f) * 1.7 + v * .39 + .075 * noise(u * 18);
        if (edge > 1.01)
          a = ink * .38f;
        put(y, x, a);
      }
    }
    for (int i = 0; i < 54; i++) {
      float x = grain(i * 27) * W + sin(t + grain(i) * 7) * 6,
            y = (grain(i * 65) * .78 + .14) * H + cos(t + grain(i) * 11) * 5;
      float intensity = clip(.35 + .65 * sin(t * 2 + 50 * grain(i * 4)));
      if (x > 0 && x < W && y > 0 && y < H && intensity > .2) {
        auto p = buf[int(y)][int(x)];
        put(int(y), int(x),
            C{(float)p[0], (float)p[1], (float)p[2]} + sun * intensity);
      }
    }
    fwrite(buf, 1, sizeof(buf), stdout);
  }
}
