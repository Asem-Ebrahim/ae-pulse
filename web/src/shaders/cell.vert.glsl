// The server as a living cell. Every connection that lands sends a ring across its skin.
#define RIPPLES 24
#define SPOTS 14
uniform float uTime;
uniform float uLoad;
uniform vec4 uRipple[RIPPLES];   // where, and when
uniform float uForce[RIPPLES];
uniform vec4 uSpot[SPOTS];       // where a program lives, and how busy it is
varying float vHeight;
varying float vRing;
varying vec3 vDir;
varying vec3 vView;
varying vec3 vNormal;

float height(vec3 d, out float ring) {
  float t = uTime * (0.10 + uLoad * 0.25);
  float h = (noise(d * 1.9 + t) - 0.5) * 0.20 + (noise(d * 4.6 - t * 1.4) - 0.5) * 0.075;
  h += 0.018 * sin(uTime * 2.1) * (0.4 + uLoad);
  ring = 0.0;
  for (int i = 0; i < RIPPLES; i++) {
    float age = uTime - uRipple[i].w;
    if (age < 0.0 || age > 2.2) continue;
    float away = acos(clamp(dot(d, uRipple[i].xyz), -1.0, 1.0));
    float front = away - age * 1.15;
    float wave = exp(-front * front * 90.0) * exp(-age * 1.9) * uForce[i];
    h += wave * 0.03;
    ring += wave;
  }
  ring = 1.0 - exp(-ring);
  for (int i = 0; i < SPOTS; i++) {
    float near = clamp(dot(d, uSpot[i].xyz), 0.0, 1.0);
    h += pow(near, 46.0) * (0.05 + 0.17 * uSpot[i].w) * step(0.001, uSpot[i].w);
  }
  return h;
}

void main() {
  vec3 d = normalize(position);
  float a, b;
  float h = height(d, vRing);
  // The slope, from two points nearby, gives the light something to hold on to.
  vec3 side = normalize(cross(d, abs(d.y) < 0.9 ? vec3(0, 1, 0) : vec3(1, 0, 0)));
  vec3 up = cross(side, d);
  float e = 0.03;
  vec3 d1 = normalize(d + side * e), d2 = normalize(d + up * e);
  vec3 p = d * (1.0 + h), p1 = d1 * (1.0 + height(d1, a)), p2 = d2 * (1.0 + height(d2, b));
  vec3 n = normalize(cross(p1 - p, p2 - p));
  if (dot(n, d) < 0.0) n = -n;
  vHeight = h;
  vDir = d;
  vec4 world = modelMatrix * vec4(p, 1.0);
  vNormal = normalize(mat3(modelMatrix) * n);
  vView = normalize(cameraPosition - world.xyz);
  gl_Position = projectionMatrix * viewMatrix * world;
}
