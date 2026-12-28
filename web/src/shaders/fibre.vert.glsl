// One connection. The whole curve is calculated here, from two points and two moments.
uniform float uTime;
uniform vec2 uSize;
uniform float uThick;
attribute vec3 from;
attribute vec3 to;
attribute vec4 life;     // opened, closed, kind (0 came in, 1 went out, 2 stays inside, 3 failed), chance
attribute float again;   // when a packet was sent again
varying float vAlong;
varying float vSide;
varying vec4 vLife;
varying float vAgain;

vec3 curve(float t) {
  if (life.z > 1.5 && dot(from, to) > -2.0 && length(to) < 1.5) {
    vec3 d = normalize(mix(from, to, t) + 0.0001);
    float far = length(from - to);
    return d * (1.04 + sin(t * 3.14159) * (0.10 + 0.24 * far) * (0.7 + 0.6 * life.w));
  }
  vec3 a = from * 1.04;
  vec3 b = from * (1.75 + life.w * 0.5) + to * 0.12;
  return mix(mix(a, b, t), mix(b, to, t), t);
}

void main() {
  float t = position.x;
  vec4 p = projectionMatrix * modelViewMatrix * vec4(curve(t), 1.0);
  vec4 q = projectionMatrix * modelViewMatrix * vec4(curve(t + 0.01), 1.0);
  vec2 along = (q.xy / q.w - p.xy / p.w) * uSize;
  vec2 across = normalize(vec2(-along.y, along.x) + 1e-6);
  p.xy += across * position.y * uThick / uSize * p.w;
  vAlong = t;
  vSide = position.y;
  vLife = life;
  vAgain = again;
  gl_Position = p;
  // A free slot.
  if (life.x < 0.0 || uTime > life.y + 1.6) gl_Position = vec4(2.0, 2.0, 2.0, 1.0);
}
