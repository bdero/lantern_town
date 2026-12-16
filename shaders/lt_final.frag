uniform sampler2D scene_tex;
uniform sampler2D bloom0;
uniform sampler2D bloom1;
uniform sampler2D bloom2;
uniform sampler2D bloom3;
uniform sampler2D bloom4;
uniform sampler2D bloom5;
uniform sampler2D flare_tex;

uniform FinalPostParams {
  vec4 bloom_fog;    // x: intensity (0.14), y: fogScatter (0.7), z: guard (1.0), w: flareIntensity (0 or 0.25)
  vec4 grade0;       // x: exposure (0.72), y: vignette (0.35), z: contrast (1.0), w: saturation (1.03)
  vec4 grade1;       // x: grain (0.012), y: time, z: levels (4..6), w: unused
  vec4 wb0123;       // bloom weights for levels 0..3
  vec4 wb45_pad;     // bloom weights for levels 4..5
  vec4 wf0123;       // fog weights for levels 0..3
  vec4 wf45_pad;     // fog weights for levels 4..5
} u;

in vec2 v_uv;
out vec4 frag_color;

const vec3 kLuma = vec3(0.2126, 0.7152, 0.0722);

vec3 RRTAndODTFit(vec3 v) {
  vec3 a = v * (v + 0.0245786) - 0.000090537;
  vec3 b = v * (0.983729 * v + 0.4329510) + 0.238081;
  return a / b;
}

vec3 AcesFilmic(vec3 color) {
  // Exact Three.js ACESFilmicToneMapping (Stephen Hill sRGB->ACES->ODT->sRGB).
  const mat3 ACESInputMat = mat3(
    vec3(0.59719, 0.07600, 0.02840),
    vec3(0.35458, 0.90834, 0.13383),
    vec3(0.04823, 0.01566, 0.83777)
  );
  const mat3 ACESOutputMat = mat3(
    vec3( 1.60475, -0.10208, -0.00327),
    vec3(-0.53108,  1.10813, -0.07276),
    vec3(-0.07367, -0.00605,  1.07602)
  );
  color /= 0.6;
  color = ACESInputMat * color;
  color = RRTAndODTFit(color);
  color = ACESOutputMat * color;
  return clamp(color, 0.0, 1.0);
}

vec3 LinearToSrgb(vec3 c) {
  vec3 lo = c * 12.92;
  vec3 hi = 1.055 * pow(max(c, vec3(0.0)), vec3(1.0 / 2.4)) - 0.055;
  return mix(lo, hi, step(vec3(0.0031308), c));
}

void AccumLevel(vec4 b, float wb, float wf, float f,
                inout vec3 bloom, inout vec3 haze, inout float wsum, inout float wall) {
  bloom += b.rgb * wb;
  float lit = b.a / max(dot(b.rgb, vec3(1.0 / 3.0)), 1e-7);
  float w = wf * clamp(1.0 - max(f - lit, 0.0) * 0.99, 0.0, 1.0);
  haze += b.rgb * w;
  wsum += w;
  wall += wf;
}

vec3 SrgbToLinear(vec3 s) {
  vec3 lo = s / 12.92;
  vec3 hi = pow((max(s, vec3(0.0)) + 0.055) / 1.055, vec3(2.4));
  return mix(lo, hi, step(vec3(0.04045), s));
}

void main() {
  vec4 src = textureLod(scene_tex, v_uv, 0.0);
  float f = clamp(src.a * u.bloom_fog.y, 0.0, 1.0);

  vec3 bloom = vec3(0.0);
  vec3 haze = vec3(0.0);
  float wsum = 0.0;
  float wall = 0.0;

  int levels = int(u.grade1.z + 0.5);
  if (levels >= 1) AccumLevel(textureLod(bloom0, v_uv, 0.0), u.wb0123.x, u.wf0123.x, f, bloom, haze, wsum, wall);
  if (levels >= 2) AccumLevel(textureLod(bloom1, v_uv, 0.0), u.wb0123.y, u.wf0123.y, f, bloom, haze, wsum, wall);
  if (levels >= 3) AccumLevel(textureLod(bloom2, v_uv, 0.0), u.wb0123.z, u.wf0123.z, f, bloom, haze, wsum, wall);
  if (levels >= 4) AccumLevel(textureLod(bloom3, v_uv, 0.0), u.wb0123.w, u.wf0123.w, f, bloom, haze, wsum, wall);
  if (levels >= 5) AccumLevel(textureLod(bloom4, v_uv, 0.0), u.wb45_pad.x, u.wf45_pad.x, f, bloom, haze, wsum, wall);
  if (levels >= 6) AccumLevel(textureLod(bloom5, v_uv, 0.0), u.wb45_pad.y, u.wf45_pad.y, f, bloom, haze, wsum, wall);

  vec3 col = mix(max(src.rgb, vec3(0.0)), bloom, u.bloom_fog.x);
  float kept = mix(1.0, wsum / max(wall, 1e-6), u.bloom_fog.z);
  col = mix(col, haze / max(wsum, 1e-6), f * kept);

  if (u.bloom_fog.w > 0.0001) {
    col += textureLod(flare_tex, v_uv, 0.0).rgb * u.bloom_fog.w;
  }

  // Film grade (`post.js`).
  vec2 from_c = v_uv - 0.5;
  col *= (1.0 - dot(from_c, from_c) * u.grade0.y * 1.6);
  col = pow(max(col, vec3(0.0)) / 0.18, vec3(u.grade0.z)) * 0.18;
  col = max(mix(vec3(dot(col, kLuma)), col, u.grade0.w), vec3(0.0));
  float grain = fract(sin(dot(v_uv * 917.3 + fract(u.grade1.y), vec2(12.9898, 78.233))) * 43758.5453) - 0.5;
  col += grain * u.grade1.x * (col + 0.02);

  // ACES Filmic tone map + sRGB-space IGN dither (ResolvePass applies final LinearToSrgb).
  vec3 mapped = AcesFilmic(max(col, vec3(0.0)) * u.grade0.x);
  vec3 srgb = LinearToSrgb(mapped);
  float ign = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
  vec3 dithered_srgb = clamp(srgb + (ign - 0.5) / 160.0, 0.0, 1.0);
  frag_color = vec4(SrgbToLinear(dithered_srgb), 1.0);
}
