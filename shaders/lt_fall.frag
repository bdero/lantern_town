uniform sampler2D noise_tex;
uniform sampler2D light_grid_tex;

uniform TownFragParams {
  vec4 cam_pos_time;
  vec4 fog_color_dens;
  vec4 fog_air_params;
  vec4 moon_dir_int;
  vec4 moon_col_sr2;
  vec4 sky_col_pad;
  vec4 ground_col_pad;
  vec4 knee_hdr;
  vec4 hdr_extra;
  vec4 wet_params;
  vec4 gao_rect;
  vec4 gao_height;
  vec4 gsh_band;
  vec4 gsh_cf_on;
  vec4 gsh_cd_lod;
  vec4 grid_info;
  vec4 grid_dims;
  mat4 mirror_vp;
  vec4 mirror_info;
  vec4 norm_info;
  vec4 relief[13];
  vec4 rough_tbl[13];
  vec4 metal_tbl[13];
} u;

in highp vec3 v_world_pos;
in vec2 v_tiles;
in vec3 v_viewvector;
in vec3 v_lit;
in vec4 v_aux_layer_clip_pk;
in vec3 v_pane_l;
in vec3 v_pane_h;
in vec2 v_fall_mask;

out vec4 frag_color;

const float kPi = 3.14159265359;
const vec3 kLuma = vec3(0.2126, 0.7152, 0.0722);
const float kGlintH2 = 2.25;
const float kGlintFade = 2.0;

vec3 UnitSafe(vec3 v) {
  return v / max(length(v), 1e-20);
}

float FogPath(float dist, float y0, float dy, float H) {
  float t = dy / H;
  float ts = t + (step(0.0, t) * 2e-3 - 1e-3);
  float a = y0 / H;
  return dist * (exp(-a) - exp(-(a + ts))) / ts;
}

float FogDepth(float dist, float y0, float dy, float dens, float H) {
  float haze = FogPath(dist, y0, dy, H) * dens;
  return haze * haze + FogPath(dist, y0, dy, u.fog_air_params.z) * u.fog_air_params.y;
}

float SpecBrdf(vec3 N, vec3 V, vec3 Lw, float rough, float f0) {
  float a = rough * rough;
  float a2 = a * a;
  vec3 H = normalize(Lw + V);
  float nh = clamp(dot(N, H), 0.0, 1.0);
  float nl = clamp(dot(N, Lw), 0.0, 1.0);
  float lh = clamp(dot(Lw, H), 0.0, 1.0);
  float den = nh * nh * (a2 - 1.0) + 1.0;
  float F = pow(1.0 - lh, 5.0) * (1.0 - f0) + f0;
  return (a2 / (den * den * max(lh * lh, 0.1) * (a + 0.5) * (4.0 * kPi))) * nl * F;
}

vec3 EvalGlints(vec3 wp, vec3 N, vec3 V, float rough, float f0) {
  vec2 gp = (wp.xz - u.grid_info.xy) / u.grid_info.z;
  vec2 cell = clamp(floor(gp), vec2(0.0), u.grid_dims.xy - vec2(1.0));
  vec2 cf = clamp(gp - cell, vec2(0.0), vec2(1.0));
  int W = int(u.grid_dims.z + 0.5);
  int K = int(u.grid_dims.w + 0.5);
  int ix = int(cell.x + 0.5) * W;
  int iz = int(cell.y + 0.5);
  vec4 T = texelFetch(light_grid_tex, ivec2(ix, iz), 0);
  float tau = mix(mix(T.x, T.y, cf.x), mix(T.z, T.w, cf.x), cf.y);
  float band = max(tau * (kGlintFade - 1.0), 1e-6);
  float rf = u.grid_info.w;

  vec3 sum = vec3(0.0);
  for (int k = 0; k < 8; k++) {
    if (k >= K) break;
    vec4 A = texelFetch(light_grid_tex, ivec2(ix + 1 + 2 * k, iz), 0);
    vec4 B = texelFetch(light_grid_tex, ivec2(ix + 2 + 2 * k, iz), 0);
    vec3 Lv = A.xyz - wp;
    float h2 = dot(Lv.xz, Lv.xz) + kGlintH2;
    float hq = h2 / (A.w * A.w);
    float hw = clamp(1.0 - hq * hq, 0.0, 1.0);
    float e = dot(B.rgb, kLuma) * hw * hw / (h2 * (h2 * rf + 1.0));
    float win = smoothstep(0.0, 1.0, (e - tau) / band);
    float d2 = max(dot(Lv, Lv), 0.01);
    float d = sqrt(d2);
    float q = d / A.w;
    float q4 = (q * q) * (q * q);
    float w = clamp(1.0 - q4, 0.0, 1.0);
    float cap = mix(1.0, B.w, smoothstep(-0.42, 0.3, -Lv.y / d));
    sum += B.rgb * (w * w / (d2 * (d2 * rf + 1.0))) * cap * win * SpecBrdf(N, V, Lv / d, rough, f0);
  }
  vec3 moon = (u.moon_col_sr2.rgb * u.moon_dir_int.w) * SpecBrdf(N, V, u.moon_dir_int.xyz, rough, f0);
  return sum + moon;
}

void main() {
  if (v_aux_layer_clip_pk.z < 0.0) {
    discard;
  }

  vec3 wp = v_world_pos;
  vec3 cam_pos = u.cam_pos_time.xyz;
  float t = u.cam_pos_time.w * 1.6;
  vec3 to_cam = cam_pos - wp;
  float view_dist = length(to_cam);
  vec3 V = to_cam / max(view_dist, 1e-6);

  float aux = v_aux_layer_clip_pk.x;
  float brk = clamp(v_fall_mask.x, 0.0, 1.0);
  float white = clamp(v_fall_mask.y, 0.0, 1.0);
  float u0 = v_tiles.x;
  float v = -v_tiles.y;

  float uu = u0 + (texture(noise_tex, vec2(u0 * 0.9, v * 0.31 + t * 0.21)).a - 0.5) * (brk * 0.05 + 0.012);
  vec4 s1 = texture(noise_tex, vec2(uu * 3.1, v * 0.23 + t * 0.42));
  vec4 s2 = texture(noise_tex, vec2(uu * 8.3 + 0.37, v * 0.5 + t * 0.9));
  vec4 s3 = texture(noise_tex, vec2(uu * 1.3 + 0.71, v * 0.62 + t * 1.1));
  float body = s1.r * (brk * -0.2 + 0.47) + s2.g * 0.25 + s3.b * (brk * 0.2 + 0.28);
  float thr = mix(0.16, 0.61, brk * (brk * 0.35 + 0.65)) - white * 0.14;
  float a = smoothstep(thr, thr + 0.06, body);
  float rim = a * (1.0 - smoothstep(thr + 0.05, thr + 0.16, body));
  float fib = smoothstep(0.42, 0.7, s2.g * 0.55 + s1.b * 0.45);
  float air = brk * (brk * 0.5 + 0.5);
  float foam = clamp(white + (fib * 0.26 + 0.06) + air * (fib * 0.4 + 0.36) + rim * brk * 0.5, 0.0, 1.0);
  float bead = smoothstep(0.8, 0.92, s2.b * 0.6 + s1.a * 0.4) * a * (brk * 0.8 + 0.2);

  float veil = mix(0.22, 0.95, max(foam, bead));
  vec3 flit = mix(v_lit, vec3(0.81, 0.88, 0.9) * dot(v_lit, kLuma), 0.5);
  float op = a * veil * aux;
  vec3 col = (flit * (foam * 0.8 + 0.03) + vec3(0.62, 0.74, 0.79) * (bead * 0.3)) / veil;

  float hgt = (body * 1.6 + smoothstep(thr - 0.02, thr + 0.2, body)) * 0.012;
  vec3 dpx = dFdx(wp);
  vec3 dpy = dFdy(wp);
  vec3 N0 = UnitSafe(cross(dpx, dpy));
  vec3 R1 = cross(dpy, N0);
  vec3 R2 = cross(N0, dpx);
  float det = dot(dpx, R1);
  float side_sign = (dot(N0, V) >= 0.0) ? 1.0 : -1.0;
  vec3 Nf = UnitSafe(N0 * (det * side_sign) - (R1 * dFdx(hgt) + R2 * dFdy(hgt)));
  vec3 sp = EvalGlints(wp, Nf, V, mix(0.08, 0.6, foam), 0.02);
  col += sp * (a / max(op, 0.05));

  float dy = wp.y - cam_pos.y;
  float fog_amt = 1.0 - exp(-FogDepth(view_dist, cam_pos.y, dy, u.fog_color_dens.w, u.fog_air_params.x));
  col = mix(col, u.fog_color_dens.rgb, fog_amt);

  frag_color = vec4(max(col, vec3(0.0)), clamp(op, 0.0, 1.0));
}
