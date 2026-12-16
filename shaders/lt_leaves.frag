uniform sampler2DArray layer_tex;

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

vec3 KneeRoll(vec3 c) {
  float m = u.knee_hdr.x;
  float t = m * 0.35;
  float Lm = max(max(c.r, c.g), max(c.b, 1e-4));
  float x = max(Lm - t, 0.0) / max(m - t, 1e-4);
  float Lk = min(Lm, t) + (m - t) * (x / (x + 1.0));
  return c * mix(1.0, Lk / Lm, step(0.001, m));
}

void main() {
  if (v_aux_layer_clip_pk.z < 0.0) {
    discard;
  }
  float aux = v_aux_layer_clip_pk.x;
  int layer_i = int(floor(v_aux_layer_clip_pk.y + 0.5));
  vec4 t = texture(layer_tex, vec3(v_tiles * (aux * u.hdr_extra.w), float(layer_i)));
  vec2 cell = fract(v_tiles) * 2.0 - 1.0;
  float h = t.a * 2.0 - 1.0;
  if (h <= smoothstep(0.45, 1.0, length(cell)) * 0.8 + 0.33) {
    discard;
  }

  vec3 cam_pos = u.cam_pos_time.xyz;
  float view_dist = length(v_world_pos - cam_pos);
  float dy = v_world_pos.y - cam_pos.y;
  float fog_amt = 1.0 - exp(-FogDepth(view_dist, cam_pos.y, dy, u.fog_color_dens.w, u.fog_air_params.x));

  vec3 col = KneeRoll(mix(t.rgb * v_lit, u.fog_color_dens.rgb, fog_amt));
  float air_tau = FogDepth(view_dist, cam_pos.y, dy, u.fog_air_params.w, u.fog_air_params.x);
  float fog_share = min(1.0 - exp(-air_tau), 0.9);
  frag_color = vec4(max(col, vec3(0.0)), fog_share);
}
