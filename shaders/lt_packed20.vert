uniform TownVertInfo {
  mat4 camera_transform;
  vec4 cam_pos_bias;
  vec4 min_pos_q;
  vec4 pull_uv_col;     // x: pullM, y: pullShare, z: uvRange, w: colourScale
  vec4 pane_dir_clip;   // x: paneR, y: dirMax, z: clipEnabled, w: clipY
  vec4 kind_pad;        // x: subMesh kind (0..4)
} u;

in uvec4 a_p0;
in uint a_p1;

out highp vec3 v_world_pos;
out vec2 v_tiles;
out vec3 v_viewvector;
out vec3 v_lit;
out vec4 v_aux_layer_clip_pk;
out vec3 v_pane_l;
out vec3 v_pane_h;
out vec2 v_fall_mask;

void main() {
  uint px = a_p0.x & 0xFFFFu;
  uint py = a_p0.x >> 16u;
  uint pz = a_p0.y & 0xFFFFu;
  uint layer_u = a_p0.y >> 16u;
  uint uvx_u = a_p0.z & 0xFFFFu;
  uint uvy_u = a_p0.z >> 16u;
  uint cr_u = a_p0.w & 0xFFFFu;
  uint cg_u = a_p0.w >> 16u;
  uint cb_u = a_p1 & 0xFFFFu;
  uint aux_u = a_p1 >> 16u;

  vec3 wp = u.min_pos_q.xyz + vec3(float(px), float(py), float(pz)) * u.min_pos_q.w;
  float aux = float(aux_u) / 65535.0;
  float layer = float(layer_u);

  // Pull glowing vertices (aux == 65535 or 65533) or all glass vertices (kind == 1) toward eye.
  float kind = u.kind_pad.x;
  float is_glass = step(0.5, kind) * step(kind, 1.5);
  float pull_opaque = step(65534.5, float(aux_u))
      + step(65532.5, float(aux_u)) * step(float(aux_u), 65533.5);
  float pull_w = max(is_glass, pull_opaque);
  vec3 to_cam = u.cam_pos_bias.xyz - wp;
  float dist = length(to_cam);
  float pull_t = min(u.pull_uv_col.x / max(dist, 1e-3) + u.pull_uv_col.y, 0.5);
  wp += to_cam * (pull_t * pull_w);

  v_world_pos = wp;
  v_viewvector = u.cam_pos_bias.xyz - wp;
  // Tiles: uv * (65535/65536) - 0.5 -> * 2 * uv_range.
  vec2 uv_norm = vec2(float(uvx_u), float(uvy_u)) / 65536.0;
  v_tiles = (uv_norm - 0.5) * (2.0 * u.pull_uv_col.z);

  vec3 col_sqrt = vec3(float(cr_u), float(cg_u), float(cb_u)) / 65535.0;
  v_lit = col_sqrt * col_sqrt * u.pull_uv_col.w;

  float clip_dist = u.pane_dir_clip.z > 0.5 ? (wp.y - u.pane_dir_clip.w) : 1.0;
  float pane_pk = float(layer_u) / 64.0;
  v_aux_layer_clip_pk = vec4(aux, layer, clip_dist, pane_pk);

  // Glass burner vector + hue packed in UV uint16s (`glass.js`).
  float hi_x = floor(float(uvx_u) / 256.0);
  float lo_x = float(uvx_u) - hi_x * 256.0;
  float hi_y = floor(float(uvy_u) / 256.0);
  float lo_y = float(uvy_u) - hi_y * 256.0;
  float hg = floor(hi_y / 16.0);
  float has_burner = step(0.5, hg);
  v_pane_l = (vec3(lo_x, hi_x, lo_y) - 128.0) * (u.pane_dir_clip.x / 127.0) * has_burner;
  v_pane_h = vec3(has_burner, hg / 15.0, (hi_y - hg * 16.0) / 15.0);

  // Falling water break-up & foam masks packed in layer uint16 (`fall.js`).
  float wq = floor(float(layer_u) / 16.0);
  v_fall_mask = vec2(float(layer_u) - wq * 16.0, wq) / 15.0;

  gl_Position = u.camera_transform * vec4(wp, 1.0);
}
