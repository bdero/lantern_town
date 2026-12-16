uniform sampler2D src_tex;

uniform DownsampleParams {
  vec4 texel_mode; // xy: 1/srcSize, z: mode (0 = plain mip, 1 = bloom down2, 2 = bloom down4), w: srcMip
} u;

in vec2 v_uv;
out vec4 frag_color;

void main() {
  float mode = u.texel_mode.z;
  float src_mip = u.texel_mode.w;
  vec2 t = u.texel_mode.xy;

  if (mode < 0.5) {
    // Plain 4-tap bilinear mip downsample for planar mirror pyramid.
    vec4 s = textureLod(src_tex, v_uv + vec2(-t.x, -t.y), src_mip)
           + textureLod(src_tex, v_uv + vec2( t.x, -t.y), src_mip)
           + textureLod(src_tex, v_uv + vec2(-t.x,  t.y), src_mip)
           + textureLod(src_tex, v_uv + vec2( t.x,  t.y), src_mip);
    frag_color = s * 0.25;
    return;
  }

  vec4 c;
  if (mode > 1.5) {
    c = (textureLod(src_tex, v_uv + t, 0.0)
       + textureLod(src_tex, v_uv - t, 0.0)
       + textureLod(src_tex, v_uv + vec2(t.x, -t.y), 0.0)
       + textureLod(src_tex, v_uv + vec2(-t.x, t.y), 0.0)) * 0.25;
  } else {
    c = textureLod(src_tex, v_uv, 0.0);
  }
  vec3 rgb = min(max(c.rgb, vec3(0.0)), vec3(256.0));
  float lum = dot(rgb, vec3(1.0 / 3.0));
  frag_color = vec4(rgb, clamp(c.a, 0.0, 1.0) * lum);
}
