uniform float uTime;
uniform vec3 uLife;
uniform vec3 uIn;
uniform vec3 uHot;
varying float vAlong;
varying float vSide;
varying vec4 vLife;
varying float vAgain;

// A drop of light with a tail behind it.
float drop(float at, float head, float direction) {
  float behind = (head - at) * direction;
  return step(0.0, behind) * exp(-behind * 9.0);
}

void main() {
  float age = uTime - vLife.x;
  float gone = max(uTime - vLife.y, 0.0);
  float kind = vLife.z;
  float core = exp(-vSide * vSide * 7.0);
  float shown = smoothstep(0.0, 0.18, age) * exp(-gone * 2.6);

  bool came = kind < 0.5;
  vec3 color = came ? uIn : mix(uLife, vec3(1.0), 0.12);
  float light = (kind > 1.5 ? 0.05 : 0.13) * shown;
  // The question travels first. The answer goes the other way when the connection ends.
  float first = came ? 1.0 - age * 1.9 : age * 1.9;
  if (age < 0.75) light += drop(vAlong, first, came ? -1.0 : 1.0) * (kind > 1.5 ? 0.5 : 1.3);
  if (gone > 0.0 && gone < 0.8 && kind < 2.5) {
    float back = came ? gone * 1.7 : 1.0 - gone * 1.7;
    light += drop(vAlong, back, came ? 1.0 : -1.0) * (kind > 1.5 ? 0.35 : 1.0);
  }
  if (kind > 2.5) {
    color = uHot;
    light = (0.25 + 1.6 * drop(vAlong, min(age * 1.9, 0.9), 1.0)) * exp(-age * 1.8);
  }
  float late = uTime - vAgain;
  if (late >= 0.0 && late < 0.5) {
    color = mix(color, uHot, 1.0 - late * 2.0);
    light += (1.0 - late * 2.0) * 0.55;
  }
  float end = came || kind < 1.5 ? smoothstep(1.0, 0.78, vAlong) : 1.0;
  gl_FragColor = vec4(min(color * light * core * end, 3.0), 1.0);
  #include <colorspace_fragment>
}
