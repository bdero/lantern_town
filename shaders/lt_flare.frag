uniform sampler2D bright_tex;

uniform FlareParams {
  vec4 params0; // x: aspect, y: range (2.0), z: curve (0.5), w: chroma (0.012)
  vec4 params1; // x: haloWidth (0.42), y: haloIntensity (0.35), zw: unused
} u;

in vec2 v_uv;
out vec4 frag_color;

vec3 SampleBright(vec2 p) {
  vec3 c = textureLod(bright_tex, clamp(p, vec2(0.0), vec2(1.0)), 0.0).rgb;
  float m = max(max(c.r, c.g), c.b) / u.params0.y;
  float e = smoothstep(0.0, 0.12, p.x) * smoothstep(0.0, 0.12, 1.0 - p.x)
          * smoothstep(0.0, 0.12, p.y) * smoothstep(0.0, 0.12, 1.0 - p.y);
  return c * pow(max(m, 1e-3), u.params0.z - 1.0) * e;
}

vec3 GhostSplit(vec2 cen, float s) {
  float ch = u.params0.w;
  return vec3(
    SampleBright(cen * ((1.0 + ch) * s) + 0.5).r,
    SampleBright(cen * s + 0.5).g,
    SampleBright(cen * ((1.0 - ch) * s) + 0.5).b
  );
}

vec3 RingTap(vec2 n, vec2 asp, float k) {
  vec2 p = v_uv + n * (u.params1.x * k) / asp;
  float fall = pow(clamp(1.0 - length((p - 0.5) * asp) / 0.9, 0.0, 1.0), 3.0);
  return SampleBright(p) * fall;
}

void main() {
  vec2 cen = v_uv - 0.5;
  vec2 asp = vec2(u.params0.x, 1.0);
  vec3 sum = vec3(0.0);
  sum += GhostSplit(cen, -1.5) * vec3(1.0, 0.8, 0.45) * 0.5;
  sum += GhostSplit(cen,  2.5) * vec3(1.0, 0.95, 0.6) * 0.3;
  sum += GhostSplit(cen,  0.7) * vec3(0.45, 0.8, 1.0) * 0.22;
  sum += GhostSplit(cen, -0.4) * vec3(0.5, 1.0, 0.45) * 0.12;
  sum += GhostSplit(cen, -0.2) * vec3(0.9, 0.5, 1.0) * 0.06;
  sum += GhostSplit(cen, -0.1) * vec3(0.6, 0.7, 1.0) * 0.03;

  vec2 da = -cen * asp;
  float r = length(da);
  vec2 n = da / max(r, 1e-4);
  float ch = u.params0.w;
  vec3 ring = vec3(
    RingTap(n, asp, 1.0 + ch).r,
    RingTap(n, asp, 1.0).g,
    RingTap(n, asp, 1.0 - ch).b
  );
  sum += ring * (u.params1.y * smoothstep(0.0, 0.15, r));
  frag_color = vec4(max(sum, vec3(0.0)), 1.0);
}
