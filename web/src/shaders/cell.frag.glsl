#define SPOTS 14
uniform float uTime;
uniform float uTrouble;
uniform vec4 uSpot[SPOTS];
uniform float uBad[SPOTS];
uniform vec3 uLife;
uniform vec3 uHot;
varying float vHeight;
varying float vRing;
varying vec3 vDir;
varying vec3 vView;
varying vec3 vNormal;

void main() {
  vec3 n = normalize(vNormal);
  float facing = clamp(dot(n, normalize(vView)), 0.0, 1.0);
  float rim = pow(1.0 - facing, 2.6);
  vec3 life = mix(uLife, uHot, uTrouble * 0.55);

  // Lines of equal height, like on a map. They move as the cell breathes.
  float level = vHeight * 46.0;
  float width = fwidth(level);
  float line = 1.0 - smoothstep(0.0, 1.5, abs(fract(level - 0.5) - 0.5) / max(width, 0.0001));
  line *= 1.0 - smoothstep(0.35, 0.9, width);

  vec3 color = vec3(0.004, 0.010, 0.016) + life * 0.035 * facing;
  color += life * line * (0.10 + 0.2 * rim);
  color += life * rim * 0.34;
  color += (life + 0.12) * vRing * (0.035 + line * 0.55);

  for (int i = 0; i < SPOTS; i++) {
    float near = clamp(dot(vDir, uSpot[i].xyz), 0.0, 1.0);
    float glow = pow(near, 60.0) * uSpot[i].w * 0.16 + pow(near, 900.0) * step(0.001, uSpot[i].w);
    color += mix(life, uHot * 1.5, uBad[i]) * glow * 1.25;
  }
  gl_FragColor = vec4(min(color, 2.0), 1.0);
  #include <colorspace_fragment>
}
