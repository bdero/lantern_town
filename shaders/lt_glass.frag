uniform sampler2D noise_tex;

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

void main() {
  if (v_aux_layer_clip_pk.z < 0.0) {
    discard;
  }

  vec3 wp = v_world_pos;
  vec3 cam_pos = u.cam_pos_time.xyz;
  vec3 to_cam = cam_pos - wp;
  float view_dist = length(to_cam);
  vec3 V = to_cam / max(view_dist, 1e-6);

  float aux = v_aux_layer_clip_pk.x;
  float pk = v_aux_layer_clip_pk.w;
  float is_clear = step(0.25, pk);
  float front_f = gl_FrontFacing ? 1.0 : 0.0;
  if (max(front_f, is_clear) < 0.5) {
    discard;
  }

  vec3 Lv = v_pane_l;
  vec3 hv = v_pane_h;
  float d2 = dot(Lv, Lv);
  float along = dot(Lv, V);
  float r2 = max(d2 - along * along, 0.0);

  vec3 dpx = dFdx(wp);
  vec3 dpy = dFdy(wp);
  vec3 N0 = UnitSafe(cross(dpx, dpy));
  float ndv = abs(dot(N0, V));
  float near_b = 1.0 - smoothstep(0.2, 1.0, d2);
  vec3 hue = vec3(1.0, hv.y, hv.z);

  float ax = dot(dpx, V);
  float ay = dot(dpy, V);
  float f2 = max(max(dot(dpx, dpx) - ax * ax, dot(dpy, dpy) - ay * ay), 0.0) * 0.25;

  // Glowing pane: mantle glare (`glass.js`).
  float dirt = clamp((aux - 0.22) / (0.68 * 0.7), 0.0, 1.0);
  float cover = max(aux, mix(0.22, 0.9, pow(1.0 - ndv, 4.0)));
  float k = hv.x * near_b;
  float sc = 0.04 * 0.04;
  float sb = 0.085 * 0.085;
  float core = exp(r2 / (-2.0 * (f2 + sc))) * (sc / (f2 + sc));
  float body = pow(r2 / (f2 * 2.0 + sb) + 1.0, -1.5) * (sb / (f2 * 2.0 + sb));
  vec3 glare = mix(hue, vec3(1.0), 0.45) * (core * 1.2 * u.hdr_extra.y)
      + hue * vec3(1.0, 0.8, 0.52) * (body * 0.5 * (dirt * 0.6 + 0.8));
  vec3 even = vec3(1.0, 0.82, 0.65) * 0.3
      * ((dirt * 0.6 + 0.8 + ndv * 0.5) / (dirt * 0.6 + 1.05)) * (aux / max(cover, 1e-4));
  vec3 glow_pane = v_lit * mix(vec3(1.0), even, k) + glare * (k / max(cover, 1e-4));

  // Clear pane: burner light on dirt + specular lobe (`glass.js`).
  float side_sign = (dot(N0, V) >= 0.0) ? 1.0 : -1.0;
  vec3 Ng = N0 * side_sign;
  float dl = sqrt(max(d2, 1e-4));
  vec3 Ld = Lv / dl;
  float capL = mix(1.0, u.mirror_info.w, smoothstep(-0.42, 0.3, -Ld.y));
  vec3 rad = hue * (pk * capL / max(d2, 0.01));
  vec4 grain = texture(noise_tex, vec2(wp.x + wp.z * 0.73, wp.y + wp.z * 0.41) * 9.0);
  float dirtC = clamp(max((aux - 0.16) / (0.74 * 0.7), 0.4) + (grain.r - 0.5) * 0.15 + (grain.b - 0.5) * 0.1, 0.0, 1.0);
  float roughC = clamp(max(mix(0.05, 0.55, dirtC), sqrt(f2) / dl * 2.0), 0.12, 1.0);
  vec3 hot = rad * (SpecBrdf(Ng, V, Ld, roughC, 0.04) * 0.5);
  float hotL = dot(hot, kLuma);
  vec3 pin = rad * (SpecBrdf(Ng, V, Ld, clamp(sqrt(f2) / dl * 2.0, 0.1, 1.0), 0.04) * 0.5);
  float pinL = dot(pin, kLuma);
  vec3 lamp = rad * (vec3(0.12, 0.11, 0.09) * dirtC * clamp(dot(Ng, Ld), 0.0, 1.0) * (0.3 / kPi))
      + hot * (12.0 / max(12.0 + hotL, 1e-6))
      + pin * (40.0 / max(40.0 + pinL, 1e-6));
  float coverC = max(aux, mix(0.16, 0.9, max(pow(1.0 - ndv, 4.0), dirtC * 0.7)));
  float kc = is_clear * hv.x * near_b;

  vec3 col = mix(glow_pane, v_lit + lamp * kc, is_clear);
  float dy = wp.y - cam_pos.y;
  float fog_amt = 1.0 - exp(-FogDepth(view_dist, cam_pos.y, dy, u.fog_color_dens.w, u.fog_air_params.x));
  col = mix(col, u.fog_color_dens.rgb, fog_amt);
  float opacity = mix(mix(aux, cover, k), mix(aux, coverC, kc), is_clear) * max(front_f, is_clear);

  frag_color = vec4(max(col, vec3(0.0)), clamp(opacity, 0.0, 1.0));
}
