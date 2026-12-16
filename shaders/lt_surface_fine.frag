uniform sampler2DArray layer_tex;
uniform sampler2DArray normal_tex;
uniform sampler2D noise_tex;
uniform sampler2D gao_tex;
uniform sampler2D light_grid_tex;
uniform sampler2D mirror_tex;

uniform TownFragParams {
  vec4 cam_pos_time;     // xyz: camera position, w: time (s)
  vec4 fog_color_dens;   // rgb: fog color, w: fog density (0.0075)
  vec4 fog_air_params;   // x: fog height (18), y: mist (0), z: mistHeight (5), w: airDensity (0.04)
  vec4 moon_dir_int;     // xyz: moonDir (unit), w: moon * 0.5
  vec4 moon_col_sr2;     // rgb: moon_col, w: source_radius^2
  vec4 sky_col_pad;      // rgb: look.sky, w: fineR
  vec4 ground_col_pad;   // rgb: look.ground, w: normalsOn
  vec4 knee_hdr;         // x: knee (2.0), y: kneeGlow (2.8), z: hdrGlow (1.5), w: hdrHot (2.5)
  vec4 hdr_extra;        // x: hdrTop (48), y: hdrCore (8), z: hdrNeon (2.5), w: cutAux (4)
  vec4 wet_params;       // x: wetAmt (0.68), y: puddleRough (0.09), z: filmRough (0.17), w: poolCap (1.0)
  vec4 gao_rect;         // x: x0, y: z0, z: sx, w: sz
  vec4 gao_height;       // x: h0, y: hs, z: floor, w: gaoOn (0 or 1)
  vec4 gsh_band;         // x: b0, y: b1, z: b2, w: b3
  vec4 gsh_cf_on;        // rgb: cF, w: gshOn (0 or 1)
  vec4 gsh_cd_lod;       // rgb: cD, w: log2(span / texel)
  vec4 grid_info;        // x: x0, y: z0, z: G, w: rf
  vec4 grid_dims;        // x: nx, y: nz, z: W (2*K+1), w: K
  mat4 mirror_vp;        // planar mirror view-projection matrix
  vec4 mirror_info;      // x: groundY, y: focal, z: mirrorOn (0 or 1), w: capUp (0.25)
  vec4 norm_info;        // x: n0, y: n1, z: count, w: mirrorPassActive (0 or 1)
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
in vec3 v_dir_g;
in vec2 v_dir_r;

out vec4 frag_color;

const float kPi = 3.14159265359;
const vec3 kLuma = vec3(0.2126, 0.7152, 0.0722);
const float kGlintH2 = 2.25;
const float kGlintFade = 2.0;

float PerLayer(vec4 tbl[13], int idx) {
  int ci = clamp(idx, 0, 51);
  return tbl[ci >> 2][ci & 3];
}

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

vec3 EmitLift(vec3 c, float glowing) {
  float Lm = max(max(c.r, c.g), max(c.b, 1e-4));
  float k = min(u.knee_hdr.z * pow(max(Lm, 1.0), u.knee_hdr.w), max(u.hdr_extra.x / Lm, 1.0));
  return c * mix(1.0, k, glowing);
}

vec3 KneeRoll(vec3 c, float glowing, float lift) {
  float m = mix(u.knee_hdr.x, max(u.knee_hdr.y, u.knee_hdr.x) * lift, glowing);
  float t = m * 0.35;
  float Lm = max(max(c.r, c.g), max(c.b, 1e-4));
  float x = max(Lm - t, 0.0) / max(m - t, 1e-4);
  float Lk = min(Lm, t) + (m - t) * (x / (x + 1.0));
  return c * mix(1.0, Lk / Lm, step(0.001, u.knee_hdr.x));
}

vec3 SpecBrdf3(vec3 N, vec3 V, vec3 Lw, float rough, vec3 f0) {
  float a = rough * rough;
  float a2 = a * a;
  vec3 H = normalize(Lw + V);
  float nh = clamp(dot(N, H), 0.0, 1.0);
  float nl = clamp(dot(N, Lw), 0.0, 1.0);
  float lh = clamp(dot(Lw, H), 0.0, 1.0);
  float den = nh * nh * (a2 - 1.0) + 1.0;
  vec3 F = pow(1.0 - lh, 5.0) * (vec3(1.0) - f0) + f0;
  return (a2 / (den * den * max(lh * lh, 0.1) * (a + 0.5) * (4.0 * kPi))) * nl * F;
}

vec3 EvalGlintsOwn(vec3 wp, vec3 N, vec3 V, float rough, vec3 f0, float own) {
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
    float head = 1.0 - smoothstep(0.5, 2.0, d2);
    vec3 one = B.rgb * (w * w / (d2 * (d2 * rf + 1.0))) * cap * win * SpecBrdf3(N, V, Lv / d, rough, f0);
    sum += one * max(own, head);
  }
  vec3 moon = (u.moon_col_sr2.rgb * u.moon_dir_int.w) * SpecBrdf3(N, V, u.moon_dir_int.xyz, rough, f0);
  return sum + moon * own;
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

  float aux = v_aux_layer_clip_pk.x;
  float layer_f = v_aux_layer_clip_pk.y;
  int layer_i = int(floor(layer_f + 0.5));
  float glowing = step(0.75, aux);

  vec4 tx = texture(layer_tex, vec3(v_tiles, float(layer_i)));
  float relief_m = PerLayer(u.relief, layer_i) * 2.0;

  vec3 dpx = dFdx(wp);
  vec3 dpy = dFdy(wp);
  vec3 N0 = UnitSafe(cross(dpx, dpy));
  vec3 R1 = cross(dpy, N0);
  vec3 R2 = cross(N0, dpx);
  float det = dot(dpx, R1);
  float side_sign = (dot(N0, V) >= 0.0) ? 1.0 : -1.0;
  vec3 Nf = N0 * side_sign;
  float h_rel = tx.a * relief_m;
  vec3 N = UnitSafe(N0 * (det * side_sign) - (R1 * dFdx(h_rel) + R2 * dFdy(h_rel)));

  // Ground contact AO and lantern shadows (`ground.js`).
  vec2 g_uv = (wp.xz - u.gao_rect.xy) / u.gao_rect.zw;
  vec4 sm = texture(gao_tex, g_uv);
  float dh = wp.y - (sm.g * u.gao_height.y + u.gao_height.x);
  float up = smoothstep(0.5, 0.8, abs(N0.y));
  float gao_band = smoothstep(-0.3, -0.15, dh)
      * (1.0 - smoothstep(u.gao_height.z + 0.03, u.gao_height.z + 0.12, dh));
  float gao_f = mix(1.0, pow(max(sm.r, 0.001), 3.0), gao_band * up * 0.6 * u.gao_height.w);
  float gao_fs = gao_f;

  float sh_w = smoothstep(u.gsh_band.x, u.gsh_band.y, dh)
      * (1.0 - smoothstep(u.gsh_band.z, u.gsh_band.w, dh)) * up;
  float sh_v = sm.b * sm.b;
  float sh_f = sm.a * sm.a;
  vec3 fill_c = u.gsh_cf_on.rgb * sh_f;
  vec3 lan_c = u.gsh_cd_lod.rgb * (1.0 - sh_f);
  float sb = textureLod(gao_tex, g_uv, u.gsh_cd_lod.w).b;
  float vb = sb * sb;
  float sh_on = u.gsh_cf_on.w * u.gao_height.w;
  float sh_c = mix(1.0, pow(clamp(sh_v / max(vb * 0.95, 0.02), 0.0, 1.0), 5.0), sh_w * sh_on);
  float sh_vs = mix(1.0, sh_v, sh_on) * sh_c;
  float sh_v_out = mix(1.0, sh_vs, sh_w);
  vec3 sh_factor = (fill_c + lan_c * mix(sh_v, sh_vs, sh_w))
      / max(fill_c + lan_c * mix(sh_v, 1.0, sh_w), vec3(1e-5))
      * mix(1.0, sh_c, 0.5);
  float gao_fg = gao_fs * sh_v_out;
  float gao_fm = gao_fs * sh_c;

  vec3 lit = v_lit * gao_f * sh_factor;
  vec3 col = tx.rgb * lit;

  float gloss = min(aux * 2.0, 1.0);
  float rough = mix(0.5, 0.08, gloss);
  float wetK = smoothstep(0.2, 0.6, gloss) * smoothstep(0.9, 0.99, Nf.y) * (1.0 - glowing);

  // Per-pixel directional baked light + normal/roughness array (`perpixel.js`).
  float fineR = max(u.sky_col_pad.w, 12.0);
  float kd = 1.0 - smoothstep(fineR * 0.6, fineR + 0.01, length(cam_pos.xz - wp.xz));
  float li = floor(layer_f + 0.5);
  float has_norm = step(u.norm_info.x, li) * (1.0 - step(u.norm_info.y, li))
      * u.ground_col_pad.w * (1.0 - wetK) * kd;
  float n_slice = clamp(li - u.norm_info.x, 0.0, max(u.norm_info.z - 1.0, 0.0));
  vec4 nq = texture(normal_tex, vec3(v_tiles, n_slice));
  float mx = nq.x * 2.0 - 1.0;
  float my = (nq.y * 2.0 - 1.0) * -1.0; // nflip = -1
  float mz = sqrt(max(1.0 - mx * mx - my * my, 0.05));
  vec2 du = dFdx(v_tiles);
  vec2 dv = dFdy(v_tiles);
  vec3 Tu = R1 * du.x + R2 * dv.x;
  vec3 Tv = R1 * du.y + R2 * dv.y;
  float sc = 1.0 / sqrt(max(max(dot(Tu, Tu), dot(Tv, Tv)), 1e-30));
  vec3 nm = Tu * (mx * sc) + Tv * (my * sc) + Nf * mz;
  N = UnitSafe(mix(N, UnitSafe(nm), has_norm));
  float mean_r = PerLayer(u.rough_tbl, layer_i);
  rough = clamp(mix(rough, mix(max(mean_r, 0.5), 0.08, gloss) + (nq.z - mean_r), has_norm), 0.04, 1.0);
  vec3 f0 = mix(vec3(0.04), tx.rgb, PerLayer(u.metal_tbl, layer_i) * has_norm);

  vec3 dn = N - Nf;
  vec3 r3 = vec3(v_dir_r.x, mix(v_dir_r.x, v_dir_r.y, 0.3), v_dir_r.y);
  vec3 fill_sky = mix(u.ground_col_pad.rgb, u.sky_col_pad.rgb, Nf.y * 0.5 + 0.5);
  vec3 ka = (u.sky_col_pad.rgb - u.ground_col_pad.rgb) * 0.5 / max(fill_sky, vec3(1e-4));
  vec3 dir_light = clamp((dot(dn, v_dir_g) * r3 + dn.y * ka * (vec3(1.0) - r3)) * kd + vec3(1.0), vec3(0.0), vec3(3.0));
  col *= mix(dir_light, vec3(1.0), glowing);

  float lum = dot(lit, kLuma);
  float shiny = max(smoothstep(0.03, 0.3, gloss), has_norm) * (1.0 - glowing);
  float inLight = smoothstep(0.008, 0.08, lum);

  // Wet rain film (`wet.js`).
  float amt = u.wet_params.x;
  float lvl = smoothstep(0.95, 0.985, Nf.y);
  vec3 Ng = normalize(mix(Nf, vec3(0.0, 1.0, 0.0), lvl));
  vec3 tip = (Ng - Nf) * wetK;
  vec2 q = vec2(wp.x + wp.y * 0.37, wp.z + wp.y * 0.61);
  vec4 nLo = texture(noise_tex, q * 0.11);
  vec4 nHi = texture(noise_tex, q * 0.93 + vec2(0.31, 0.77));
  vec4 nP = texture(noise_tex, q * 0.031 + vec2(0.53, 0.17));
  float sheet = wetK * (smoothstep(0.25, 0.7, nLo.b * 0.7 + nHi.a * 0.3 + (amt - 0.5)) * 0.5 + 0.5);
  float zone = min((nP.r + nP.b * 0.35 - 0.8) * 5.0 + (amt - 0.5), u.wet_params.w);
  float low = zone + (nLo.a - 0.5) * 2.4 + (nHi.a - 0.5) * 0.3 - 0.25;
  float tt = t_sec * 0.03;
  vec2 r1 = texture(noise_tex, q * 1.3 + vec2(tt, tt * 0.7)).rg - 0.5;
  vec2 r2 = texture(noise_tex, q * 3.1 + vec2(-tt * 1.3, tt * 0.9)).ba - 0.5;

  float hgt = tx.a * 2.0 - 1.0;
  float puddle = wetK * smoothstep(0.55, 0.2, hgt + (1.0 - amt) * 0.4);
  float water = smoothstep(0.0, 0.5, low - hgt * 0.8) * smoothstep(0.985, 0.998, Nf.y) * wetK;
  float flat_w = max(max(puddle * 0.95, sheet * 0.9), water);
  float rough_w = mix(mix(mix(rough, min(rough, u.wet_params.z), sheet), 0.08, puddle), u.wet_params.y, water);
  vec2 ripple = (r1 + r2 * 0.5) * 0.03 * max(water, sheet * 0.5);
  vec3 Nw = UnitSafe(mix(normalize(N + tip), Ng, flat_w) + vec3(ripple.x, 0.0, ripple.y));
  float darken = mix(1.0, mix(1.0, 0.9, max(puddle, water)), wetK);
  col *= darken;

  float dy = wp.y - cam_pos.y;
  float fog_amt = 1.0 - exp(-FogDepth(view_dist, cam_pos.y, dy, u.fog_color_dens.w, u.fog_air_params.x));

  float nv = clamp(dot(Nw, V), 0.0, 1.0);
  float s2 = 1.0 - nv * nv;
  float fres = mix(pow(1.0 - nv, 5.0), s2 * s2, wetK) * 0.96 + 0.04;
  float ry = Nw.y * nv * 2.0 - V.y;
  vec3 env = mix(lit * 0.4, vec3(0.018, 0.034, 0.085), smoothstep(0.02, 0.45, ry))
      * (1.0 - wetK) * fres * gloss;
  vec3 glint_col = EvalGlintsOwn(wp, Nw, V, rough_w, f0, inLight);
  col += (glint_col * mix(0.6, 0.7, has_norm) + env * inLight) * (shiny * gao_fg);

  float litM = max(max(lit.r, lit.g), max(lit.b, 1e-4));
  float hued = glowing * step(layer_f, 0.5)
      * clamp(max(lit.b - lit.g, lit.g - lit.r) / litM * 12.0, 0.0, 1.0);
  float neon = max(hued, step(65531.5 / 65535.0, aux) * step(aux, 65533.5 / 65535.0));
  float neonK = mix(1.0, u.hdr_extra.z, neon);

  vec3 hdr = EmitLift(col, glowing) * neonK;
  hdr = mix(hdr, u.fog_color_dens.rgb, fog_amt);
  hdr = KneeRoll(hdr, glowing, neonK);

  if (u.norm_info.w < 0.5 && wetK > 0.005 && u.mirror_info.z > 0.5) {
    float gm = max(length(dFdx(v_tiles)), length(dFdy(v_tiles))) * 3.0;
    vec4 txm = textureGrad(layer_tex, vec3(v_tiles, float(layer_i)), vec2(gm, 0.0), vec2(0.0, gm));
    float mhgt = txm.a * 2.0 - 1.0;
    float mpuddle = wetK * smoothstep(0.55, 0.2, mhgt + (1.0 - amt) * 0.4);
    float mwater = smoothstep(0.0, 0.5, low - mhgt * 0.8) * smoothstep(0.985, 0.998, Nf.y) * wetK;
    float mflat = max(max(mpuddle * 0.95, sheet * 0.9), mwater);
    float mrough = mix(mix(mix(rough, min(rough, u.wet_params.z), sheet), 0.08, mpuddle), u.wet_params.y, mwater);
    vec2 mripple = (r1 + r2 * 0.5) * 0.03 * max(mwater, sheet * 0.5);
    float mh_rel = txm.a * relief_m;
    vec3 Nmb = UnitSafe(N0 * (det * side_sign) - (R1 * dFdx(mh_rel) + R2 * dFdy(mh_rel)));
    vec3 Nm = UnitSafe(mix(normalize(Nmb + tip), Ng, max(max(mpuddle, mwater), sheet)) + vec3(mripple.x, 0.0, mripple.y));
    float nvm = clamp(dot(Ng, V), 0.0, 1.0);
    float s2m = 1.0 - nvm * nvm;
    float shade = mix(0.3, 1.0, smoothstep(0.004, 0.05, lum));
    float proud = mix(0.8, 1.0, max(smoothstep(0.2, 0.6, mhgt), mwater));
    float m_strength = (s2m * s2m * 0.96 + 0.04) * wetK * mix(0.8, 1.0, mflat) * shade * proud * (1.0 - fog_amt) * gao_fm;
    if (m_strength > 0.005) {
      vec3 Rw = reflect(-V, Nm);
      hdr += SamplePlanarMirror(wp, Rw, mrough) * m_strength;
    }
  }

  float air_tau = FogDepth(view_dist, cam_pos.y, dy, u.fog_air_params.w, u.fog_air_params.x);
  float fog_share = min(1.0 - exp(-air_tau), 0.9);
  frag_color = vec4(max(hdr, vec3(0.0)), fog_share);
}
