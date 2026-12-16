uniform SkyVertInfo {
  mat4 camera_transform;
  vec4 cam_pos;
  vec4 pad;
} u;

in vec3 a_pos;

out highp vec3 v_world_pos;
out vec3 v_dir;
out vec3 v_viewvector;

void main() {
  v_world_pos = a_pos;
  v_dir = normalize(a_pos - u.cam_pos.xyz);
  v_viewvector = u.cam_pos.xyz - a_pos;
  gl_Position = u.camera_transform * vec4(a_pos, 1.0);
}
