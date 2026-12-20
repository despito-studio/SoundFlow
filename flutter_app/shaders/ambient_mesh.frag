#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform float uTime;
uniform float uBass;
uniform vec3 uBase;
uniform vec3 uColorA;
uniform vec3 uColorB;
uniform vec3 uColorC;
uniform float uLight;

out vec4 fragColor;

// Subtle blue-noise-like hash to eliminate 8-bit gradient banding.
float hash12(vec2 p) {
  vec3 p3 = fract(vec3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}

void main() {
  vec2 fragCoord = FlutterFragCoord().xy;
  vec2 uv = fragCoord / max(uSize, vec2(1.0));
  float aspect = uSize.x / max(uSize.y, 1.0);
  vec2 p = vec2((uv.x - 0.5) * aspect, uv.y - 0.5);

  float t = uTime * 0.22;
  float pulse = 1.0 + clamp(uBass, 0.0, 1.0) * 0.22;

  vec2 c1 = vec2(-0.36 * aspect + sin(t * 0.9) * 0.14, -0.18 + cos(t * 0.7) * 0.12);
  vec2 c2 = vec2(0.32 * aspect + cos(t * 0.8) * 0.16, 0.16 + sin(t * 0.65) * 0.14);
  vec2 c3 = vec2(0.04 * aspect + sin(t * 0.55 + 1.9) * 0.20, -0.28 + cos(t * 0.6 + 0.8) * 0.16);

  float d1 = length(p - c1);
  float d2 = length(p - c2);
  float d3 = length(p - c3);

  float w1 = exp(-d1 * d1 * (2.0 / pulse));
  float w2 = exp(-d2 * d2 * (2.4 / pulse));
  float w3 = exp(-d3 * d3 * 2.8);

  float strength = mix(0.68, 0.30, uLight);
  vec3 col = uBase;
  col = mix(col, uColorA, clamp(w1 * strength, 0.0, 0.85));
  col = mix(col, uColorB, clamp(w2 * (strength * 0.78), 0.0, 0.75));
  col = mix(col, uColorC, clamp(w3 * (strength * 0.55), 0.0, 0.60));

  // Soft edge vignette for depth in dark mode, gentle brightness lift in light mode.
  float vig = smoothstep(1.35, 0.18, length(p));
  col *= mix(0.84 + 0.16 * vig, 0.97 + 0.03 * vig, uLight);

  // Micro-dither (+/- 0.5 LSB) to prevent visible banding.
  float dither = (hash12(fragCoord) - 0.5) / 255.0;
  fragColor = vec4(clamp(col + dither, 0.0, 1.0), 1.0);
}
