uniform sampler2D noise_tex;
uniform sampler2D light_grid_tex;
uniform sampler2D mirror_tex;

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

vec2 WaveSlope(vec2 wp, float t, float ang, float fx, float fz, float v, bool use_ba, float amp) {
  float c = cos(ang);
  float sn = sin(ang);
  vec2 q = vec2(wp.x * c + wp.y * sn, wp.y * c - wp.x * sn);
  vec4 n = texture(noise_tex, vec2(q.x * fx + t * v * fx, q.y * fz + t * v * fz * 0.3));
  vec2 g = ((use_ba ? n.ba : n.rg) - 0.5) * vec2(amp, amp * fz / fx);
  return vec2(g.x * c - g.y * sn, g.x * sn + g.y * c);
}

vec3 SamplePlanarMirror(vec3 wp, vec3 Rw, float mRough) {
  float tg = 8.0 + abs(wp.y - u.mirror_info.x) * 30.0;
  vec4 C0 = u.mirror_vp * vec4(wp + vec3(Rw.x, 0.0, Rw.z) * tg, 1.0);
  vec4 D = (u.mirror_vp * vec4(0.0, 1.0, 0.0, 0.0)) * tg;
  float dl = clamp(mRough * mRough * 2.2, 0.004, 0.7);
  float lv = clamp(max(log2(max(dl * u.mirror_info.y * 0.6 * (2.0 / 5.0), 1.0)), 1.0), 0.0, 5.0);
  vec3 sum = vec3(0.0);
  float wsum = 0.0;
  for (int k = 0; k < 5; k++) {
    float ek = ((float(k) + 0.5) / 5.0) * 2.0 - 1.0;
    float wk = exp(-2.5 * ek * ek);
    vec4 c = C0 + D * max(Rw.y + dl * ek, 0.01);
    vec2 ndc = c.xy / max(c.w, 1e-3);
    vec2 uv_m = vec2(ndc.x * 0.5 + 0.5, -ndc.y * 0.5 + 0.5);
    float inside = step(0.0, uv_m.x) * step(uv_m.x, 1.0) * step(0.0, uv_m.y) * step(uv_m.y, 1.0);
    vec3 tap = min(textureLod(mirror_tex, clamp(uv_m, vec2(0.002), vec2(0.998)), lv).rgb, vec3(6.0));
    sum += tap * (wk * inside);
    wsum += wk;
  }
  return (sum / max(wsum, 1e-5)) * u.mirror_info.z;
}

void main() {
  if (v_aux_layer_clip_pk.z < 0.0) {
    discard;
  }
  vec3 wp = v_world_pos;
  vec3 cam_pos = u.cam_pos_time.xyz;
  float t_sec = u.cam_pos_time.w;
  vec3 to_cam = cam_pos - wp;
  float view_dist = length(to_cam);
  vec3 V = to_cam / max(view_dist, 1e-6);

  vec2 w1 = WaveSlope(wp.xz, t_sec, 1.2, 0.22, 0.12, 0.03, false, 0.14);
  vec2 w2 = WaveSlope(wp.xz, t_sec, 1.8, 0.9, 0.36, 0.07, true, 0.3);
  vec2 w3 = WaveSlope(wp.xz, t_sec, 1.3, 2.6, 1.1, -0.09, false, 0.3);
  vec2 w4 = WaveSlope(wp.xz, t_sec, 2.0, 7.0, 3.4, 0.1, true, 0.22);
  vec2 slow = (w1 + w2) * 0.55;
  vec2 all_w = slow + (w3 + w4) * 0.55;
  vec3 Ns = normalize(vec3(slow.x, 1.0, slow.y));
  vec3 N = normalize(vec3(all_w.x, 1.0, all_w.y));
  float nv = clamp(dot(Ns, V), 0.0, 1.0);
  float fres = pow(1.0 - nv, 5.0) * 0.98 + 0.02;

  float dy = wp.y - cam_pos.y;
  float fog_amt = 1.0 - exp(-FogDepth(view_dist, cam_pos.y, dy, u.fog_color_dens.w, u.fog_air_params.x));

  vec3 col = v_lit * 0.5
      + EvalGlints(wp, N, V, 0.08, 0.02) * 0.6
      + EvalGlints(wp, Ns, V, 0.2, 0.02) * 0.75;
  col = mix(col, u.fog_color_dens.rgb, fog_amt);

  if (u.norm_info.w < 0.5 && u.mirror_info.z > 0.5) {
    float far_w = smoothstep(4.0, 40.0, view_dist);
    float m_strength = clamp(fres * 2.5, 0.0, 1.0) * (1.0 - fog_amt);
    float m_rough = mix(0.05, 0.15, far_w);
    vec3 Rw = reflect(-V, N);
    col += SamplePlanarMirror(wp, Rw, m_rough) * m_strength;
  }

  float air_tau = FogDepth(view_dist, cam_pos.y, dy, u.fog_air_params.w, u.fog_air_params.x);
  float fog_share = min(1.0 - exp(-air_tau), 0.9);
  frag_color = vec4(max(col, vec3(0.0)), fog_share);
}
