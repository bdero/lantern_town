uniform sampler2D noise_tex;

uniform SkyFragParams {
  vec4 cam_pos_time;     // xyz: camPos, w: time
  vec4 moon_dir_pad;     // xyz: moonDir (unit)
  vec4 fog_color_dens;   // rgb: fog color, w: fog density (0.0075)
  vec4 fog_air_params;   // x: fog height (18), y: mist (0), z: mistHeight (5), w: airDensity (0.04)
} u;

in highp vec3 v_world_pos;
in vec3 v_dir;
in vec3 v_viewvector;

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

float CloudDens(vec2 pq, vec2 drift) {
  float a = texture(noise_tex, pq * 0.16 + drift).r;
  vec2 rot = vec2(pq.x * 0.44 + pq.y * 0.9, pq.y * 0.44 - pq.x * 0.9);
  float b = texture(noise_tex, rot * 0.42 + drift * 1.7).g;
  return a * 0.6 + b * 0.4;
}

void main() {
  vec3 d = normalize(v_dir);
  float h = d.y;
  float t_sec = u.cam_pos_time.w;
  vec3 cam_pos = u.cam_pos_time.xyz;
  vec3 moon_dir = normalize(u.moon_dir_pad.xyz);

  vec3 zenith = vec3(0.004, 0.009, 0.03);
  vec3 horizon = vec3(0.018, 0.034, 0.085);
  vec3 glow_street = vec3(0.026, 0.016, 0.008);
  vec3 glow_aloft = vec3(0.0075, 0.0085, 0.0125);
  vec3 cloud_col = vec3(0.05, 0.075, 0.14);
  float cover = 0.36;
  float glow_gain = 4.0;
  float cloud_gain = 2.4;

  vec3 col = mix(horizon, zenith, pow(clamp(h, 0.0, 1.0), 0.42));
  float aloft = smoothstep(9.0, 24.0, cam_pos.y);
  vec3 glow = mix(glow_street, glow_aloft, aloft) * glow_gain;
  float hh = max(h, 0.0);
  col += glow * (exp(hh * -7.0) + exp(hh * -2.4) * vec3(0.3, 0.42, 0.85));
  col = mix(col, vec3(0.006, 0.009, 0.018), smoothstep(0.0, -0.25, h));

  // Stars (`createSky`).
  vec3 p = d * 170.0;
  vec3 cell = floor(p);
  vec3 f = fract(p) - 0.5;
  float hsh = fract(sin(dot(cell, vec3(127.1, 311.7, 74.7))) * 43758.5453);
  float hs2 = fract(hsh * 91.345);
  float star = step(0.988, hsh) * smoothstep(0.22, 0.02, length(f + vec3((hs2 - 0.5) * 0.5)));
  float tw = sin(t_sec * 2.0 + hsh * 300.0) * 0.25 + 0.75;
  vec3 star_col = mix(vec3(0.75, 0.82, 1.0), vec3(1.0, 0.86, 0.7), hs2);

  // Moonlit drifting cloud deck (`createSky`).
  float md = dot(d, moon_dir);
  vec2 q = d.xz / (hh + 0.2);
  vec2 drift = vec2(t_sec * 0.0016, t_sec * 0.0006);
  float n0 = CloudDens(q, drift);
  float n1 = CloudDens(q + normalize(moon_dir.xz) * 0.3, drift);
  vec4 fine = texture(noise_tex, q * 1.3 + drift * 3.0);
  float nn = n0 + (fine.b - 0.5) * 0.14;
  float cloud = smoothstep(cover, cover + 0.2, nn) * smoothstep(-0.02, 0.06, h);
  float thin = 1.0 - smoothstep(cover + 0.08, cover + 0.3, nn);
  float side = clamp((n0 - n1) * 7.0 + 0.45, 0.0, 1.0);
  float to_moon = pow(clamp(md * 0.5 + 0.5, 0.0, 1.0), 3.0);
  vec3 cloud_lit = cloud_col * (side * (thin * 0.75 + 0.25) * (fine.a * 0.9 + 0.55) * 1.1 + 0.16) * (to_moon * 1.4 + 0.75)
      + cloud_col * (pow(clamp(md, 0.0, 1.0), 14.0) * thin * 2.5)
      + glow * (exp(hh * -4.5) * 0.8);

  col += star_col * (star * tw * (hs2 * 0.9 + 0.25) * smoothstep(0.02, 0.3, h) * (1.0 - clamp(cloud * 1.6, 0.0, 1.0)));
  col = mix(col, cloud_lit * cloud_gain, cloud);

  // Moon disc and halo.
  float disc = smoothstep(0.99965, 0.9998, md);
  float halo = exp((1.0 - md) * -900.0) * 0.06 + exp((1.0 - md) * -60.0) * 0.012;
  col += vec3(0.85, 0.9, 1.0) * (disc * 2.2 + halo);

  // Sky shell sits at 600m and fogs identically to geometry (`stage.js`).
  float view_dist = length(v_world_pos - cam_pos);
  float dy = v_world_pos.y - cam_pos.y;
  float fog_amt = 1.0 - exp(-FogDepth(view_dist, cam_pos.y, dy, u.fog_color_dens.w, u.fog_air_params.x));
  col = mix(col, u.fog_color_dens.rgb, fog_amt);

  float air_tau = FogDepth(view_dist, cam_pos.y, dy, u.fog_air_params.w, u.fog_air_params.x);
  float fog_share = min(1.0 - exp(-air_tau), 0.9);
  frag_color = vec4(max(col, vec3(0.0)), fog_share);
}
