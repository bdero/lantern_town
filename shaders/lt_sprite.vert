uniform SpriteVertInfo {
  mat4 camera_transform;
  vec4 cam_pos;   // xyz: camera position, w: 1.0 for flame, 0.0 for halo
  vec4 cam_right;
  vec4 cam_up;
} u;

in vec4 a_pos_size;
in vec4 a_col_extra;
in vec4 a_corner_misc;

out vec2 v_uv;
out vec3 v_color;
out vec4 v_params; // x: size, y: core/glow, z: speed, w: phase

void main() {
  vec3 center = a_pos_size.xyz;
  float sz = a_pos_size.w;
  bool is_flame = u.cam_pos.w > 0.5;
  vec2 scale_xy = is_flame ? vec2(sz * 0.8, sz * 1.7) : vec2(sz, sz);
  if (!is_flame) {
    vec3 to_cam = normalize(u.cam_pos.xyz - center);
    center += to_cam * a_corner_misc.z;
  }

  vec3 wp = center
      + u.cam_right.xyz * (a_corner_misc.x * scale_xy.x)
      + u.cam_up.xyz * (a_corner_misc.y * scale_xy.y);

  v_uv = is_flame
      ? vec2(a_corner_misc.x + 0.5, a_corner_misc.y + 0.02)
      : vec2(a_corner_misc.x + 0.5, a_corner_misc.y + 0.5);
  v_color = a_col_extra.rgb;
  v_params = vec4(sz, a_col_extra.w, a_corner_misc.z, a_corner_misc.w);

  gl_Position = u.camera_transform * vec4(wp, 1.0);
}
