import * as THREE from 'three';
import { OrbitControls } from 'three/addons/controls/OrbitControls.js';
import { EffectComposer } from 'three/addons/postprocessing/EffectComposer.js';
import { OutputPass } from 'three/addons/postprocessing/OutputPass.js';
import { RenderPass } from 'three/addons/postprocessing/RenderPass.js';
import { UnrealBloomPass } from 'three/addons/postprocessing/UnrealBloomPass.js';
import type { Event, Model, Open } from './model';
import cellFrag from './shaders/cell.frag.glsl';
import cellVert from './shaders/cell.vert.glsl';
import fibreFrag from './shaders/fibre.frag.glsl';
import fibreVert from './shaders/fibre.vert.glsl';
import noise from './shaders/noise.glsl';

const FIBRES = 900, RIPPLES = 24, SPOTS = 14, FOREVER = 1e9;
const LIFE = new THREE.Color('#2fe0bd'), IN = new THREE.Color('#5b86ff'), HOT = new THREE.Color('#ff4336');

/** The same text always gives the same direction, so a visitor comes from the same side. */
function direction(text: string, salt: number): THREE.Vector3 {
  let h = 2166136261 ^ salt;
  for (let i = 0; i < text.length; i++) h = Math.imul(h ^ text.charCodeAt(i), 16777619);
  const a = ((h >>> 0) % 10007) / 10007, b = ((Math.imul(h, 48271) >>> 0) % 10009) / 10009;
  const y = 1 - 2 * a, r = Math.sqrt(1 - y * y);
  return new THREE.Vector3(r * Math.cos(b * 6.2832), y, r * Math.sin(b * 6.2832));
}

interface Spot { name: string; direction: THREE.Vector3; label: HTMLElement; state: HTMLElement; heat: number; bad: number }

export class World {
  private renderer: THREE.WebGLRenderer;
  private scene = new THREE.Scene();
  private camera = new THREE.PerspectiveCamera(36, 1, 0.1, 60);
  private composer: EffectComposer;
  private bloom: UnrealBloomPass;
  private controls: OrbitControls;
  private group = new THREE.Group();
  private cell: THREE.ShaderMaterial;
  private fibre: THREE.ShaderMaterial;
  private from = new THREE.InstancedBufferAttribute(new Float32Array(FIBRES * 3), 3);
  private to = new THREE.InstancedBufferAttribute(new Float32Array(FIBRES * 3), 3);
  private life = new THREE.InstancedBufferAttribute(new Float32Array(FIBRES * 4).fill(-1), 4);
  private again = new THREE.InstancedBufferAttribute(new Float32Array(FIBRES).fill(-9), 1);
  private slots = new Map<string, number>();
  private owner: (string | null)[] = Array(FIBRES).fill(null);
  private next = 0;
  private ripple = 0;
  private spots: (Spot | null)[] = Array(SPOTS).fill(null);
  private ports = new Map<string, string>();
  private time = 0;
  private quality = 1;
  private slow = 0;
  private calm = matchMedia('(prefers-reduced-motion: reduce)');
  onFrame: (passed: number) => void = () => {};

  constructor(private canvas: HTMLCanvasElement, private labels: HTMLElement, private model: Model) {
    this.renderer = new THREE.WebGLRenderer({ canvas, antialias: false, powerPreference: 'high-performance' });
    this.scene.background = new THREE.Color('#04070c');
    this.renderer.toneMapping = THREE.ACESFilmicToneMapping;
    this.controls = new OrbitControls(this.camera, canvas);
    this.controls.enableDamping = true;
    this.controls.enablePan = false;
    this.controls.enableZoom = false;
    if (matchMedia('(pointer: coarse)').matches) canvas.style.touchAction = 'pan-y';

    const spots = Array.from({ length: SPOTS }, () => new THREE.Vector4(0, 1, 0, 0));
    this.cell = new THREE.ShaderMaterial({
      vertexShader: noise + cellVert, fragmentShader: cellFrag,
      uniforms: {
        uTime: { value: 0 }, uLoad: { value: 0 }, uTrouble: { value: 0 }, uSpot: { value: spots }, uBad: { value: Array(SPOTS).fill(0) },
        uRipple: { value: Array.from({ length: RIPPLES }, () => new THREE.Vector4(0, 1, 0, -99)) }, uForce: { value: Array(RIPPLES).fill(0) },
        uLife: { value: LIFE }, uHot: { value: HOT },
      },
    });
    this.group.add(new THREE.Mesh(new THREE.IcosahedronGeometry(1, 60), this.cell));

    const ribbon = new THREE.InstancedBufferGeometry();
    const points: number[] = [], index: number[] = [], n = 26;
    for (let i = 0; i <= n; i++) {
      points.push(i / n, -1, 0, i / n, 1, 0);
      if (i < n) index.push(i * 2, i * 2 + 1, i * 2 + 2, i * 2 + 1, i * 2 + 3, i * 2 + 2);
    }
    ribbon.setAttribute('position', new THREE.Float32BufferAttribute(points, 3));
    ribbon.setIndex(index);
    for (const [name, a] of Object.entries({ from: this.from, to: this.to, life: this.life, again: this.again })) {
      a.setUsage(THREE.DynamicDrawUsage);
      ribbon.setAttribute(name, a);
    }
    ribbon.instanceCount = FIBRES;
    this.fibre = new THREE.ShaderMaterial({
      vertexShader: fibreVert, fragmentShader: fibreFrag, transparent: true, depthWrite: false, blending: THREE.AdditiveBlending, side: THREE.DoubleSide,
      uniforms: {
        uTime: { value: 0 }, uSize: { value: new THREE.Vector2(1, 1) }, uThick: { value: 5 },
        uLife: { value: LIFE }, uIn: { value: IN }, uHot: { value: HOT },
      },
    });
    const fibres = new THREE.Mesh(ribbon, this.fibre);
    fibres.frustumCulled = false;
    this.group.add(fibres);
    this.scene.add(this.group);

    this.composer = new EffectComposer(this.renderer, new THREE.WebGLRenderTarget(1, 1, { type: THREE.HalfFloatType, samples: 4 }));
    this.composer.addPass(new RenderPass(this.scene, this.camera));
    this.bloom = new UnrealBloomPass(new THREE.Vector2(1, 1), 0.3, 0.5, 0.5);
    this.composer.addPass(this.bloom);
    this.composer.addPass(new OutputPass());
    new ResizeObserver(() => this.resize()).observe(canvas.parentElement!);
    this.resize();
    let last = performance.now();
    this.renderer.setAnimationLoop((now) => {
      const passed = Math.max(0, (now - last) / 1000);
      last = now;
      this.frame(passed);
    });
  }

  clear(): void {
    this.slots.clear();
    this.owner.fill(null);
    (this.life.array as Float32Array).fill(-1);
    this.life.needsUpdate = true;
    this.ports.clear();
    for (const s of this.spots) s?.label.remove();
    this.spots.fill(null);
  }

  /** Programs keep their place. The first ones get the places at the front. */
  private spot(name: string): Spot | null {
    const known = this.spots.find((s) => s?.name === name);
    if (known) return known;
    let i = this.spots.indexOf(null);
    if (i < 0) {
      i = this.spots.findIndex((s) => !this.model.programs.has(s!.name));
      if (i < 0) return null;
      this.spots[i]!.label.remove();
    }
    const angle = [0.15, 1.35, -1.05, 2.5, 3.7][i % 5] + Math.floor(i / 5) * 0.62;
    const y = [0.12, 0.5, 0.42, -0.3, 0.55, -0.62, -0.5, 0.78, -0.12, 0.1, -0.8, 0.88, 0.3, -0.45][i];
    const r = Math.sqrt(1 - y * y);
    const label = document.createElement('div');
    label.className = 'label';
    const b = document.createElement('b'), state = document.createElement('span');
    b.textContent = name;
    label.append(b, state);
    this.labels.append(label);
    return (this.spots[i] = { name, direction: new THREE.Vector3(r * Math.sin(angle), y, r * Math.cos(angle)), label, state, heat: 0.15, bad: 0 });
  }

  private add(e: Open, kind: number): void {
    const spot = this.spot(e.proc);
    if (!spot) return;
    let end: THREE.Vector3;
    if (e.kind === 'local') {
      const other = this.ports.get(`${e.s}:${e.port}`);
      const target = other && other !== e.proc ? this.spot(other) : null;
      end = target ? target.direction : spot.direction.clone().applyAxisAngle(new THREE.Vector3(0, 1, 0), 0.5);
      if (kind !== 3) kind = 2;
    } else {
      // The address gives the region and the connection the exact place.
      end = direction(e.peer, 5).multiplyScalar(1.3).add(direction(String(e.id), 9).multiplyScalar(0.55)).add(spot.direction.clone().multiplyScalar(1.5));
      end.normalize().multiplyScalar(2.5 + ((e.id * 7919) % 100) / 100);
    }
    const i = this.next;
    this.next = (i + 1) % FIBRES;
    if (this.owner[i]) this.slots.delete(this.owner[i]!);
    this.from.setXYZ(i, spot.direction.x, spot.direction.y, spot.direction.z);
    this.to.setXYZ(i, end.x, end.y, end.z);
    this.life.setXYZW(i, this.time, kind === 3 ? this.time + 1 : FOREVER, kind, ((e.id * 7907) % 101) / 101);
    this.again.setX(i, -9);
    this.owner[i] = kind === 3 ? null : `${e.s}:${e.id}`;
    if (this.owner[i]) this.slots.set(this.owner[i]!, i);
    this.touch(e.proc, kind === 2 ? 0.3 : 1);
  }

  private touch(name: string, force: number): void {
    const spot = this.spot(name);
    if (!spot) return;
    const i = this.ripple++ % RIPPLES;
    (this.cell.uniforms.uRipple.value as THREE.Vector4[])[i].set(spot.direction.x, spot.direction.y, spot.direction.z, this.time + (force === 1 ? 0.45 : 0));
    this.cell.uniforms.uForce.value[i] = force;
  }

  show(e: Event): void {
    switch (e.t) {
      case 'open':
        if (e.in) this.ports.set(`${e.s}:${e.port}`, e.proc);
        // A connection inside the server is reported by both ends. One line is enough.
        if (!(e.in && e.kind === 'local')) this.add(e, e.in ? 0 : 1);
        break;
      case 'fail': this.add(e, 3); break;
      case 'close': {
        const i = this.slots.get(`${e.s}:${e.id}`);
        if (i === undefined) break;
        // Most connections are too short to see. They stay for a moment.
        this.life.setY(i, Math.max(this.time, this.life.getX(i) + 0.55));
        this.slots.delete(`${e.s}:${e.id}`);
        this.owner[i] = null;
        break;
      }
      case 'again': {
        const i = this.slots.get(`${e.s}:${e.id}`);
        if (i !== undefined) this.again.setX(i, this.time);
        break;
      }
      case 'oom': this.touch(e.proc, 3); break;
      case 'leave':
        for (const [key, i] of this.slots) if (key.startsWith(`${e.s}:`)) { this.life.setY(i, this.time); this.slots.delete(key); this.owner[i] = null; }
    }
    this.from.needsUpdate = this.to.needsUpdate = this.life.needsUpdate = this.again.needsUpdate = true;
  }

  private resize(): void {
    const { clientWidth: w, clientHeight: h } = this.canvas.parentElement!;
    if (!w || !h) return;
    const ratio = Math.min(devicePixelRatio, w * h > 1_600_000 ? 1.25 : 1.75) * this.quality;
    this.renderer.setPixelRatio(ratio);
    this.renderer.setSize(w, h, false);
    this.composer.setPixelRatio(ratio);
    this.composer.setSize(w, h);
    this.camera.aspect = w / h;
    this.fibre.uniforms.uSize.value.set(w, h);
    const wide = w > 1000;
    // Leaves the right side to the list.
    this.camera.clearViewOffset();
    if (wide) this.camera.setViewOffset(w, h, 0, -8, w, h);
    this.camera.updateProjectionMatrix();
    if (!this.camera.position.lengthSq()) this.camera.position.set(0, 0.7, 1);
    this.camera.position.setLength(wide ? Math.max(6, 9.4 / (w / h)) : Math.max(5.4, 4.4 / Math.min(1, w / h)));
  }

  private point = new THREE.Vector3();
  private frame(passed: number): void {
    this.onFrame(Math.min(passed, 1));
    const delta = Math.min(passed, 0.1);
    this.time += delta;
    if (!document.hidden && passed < 1) {
      this.slow = Math.max(0, this.slow + (passed > 1 / 28 ? passed : -passed * 0.5));
      if (this.slow > 1.2 && this.quality > 0.45) {
        this.slow = 0;
        this.quality *= 0.72;
        this.bloom.enabled = this.quality > 0.6;
        this.resize();
      }
    }
    if (!this.calm.matches) this.group.rotation.y = Math.sin(this.time * 0.11) * 0.42;
    this.controls.update();
    const u = this.cell.uniforms, ease = 1 - Math.exp(-delta * 4);
    u.uTime.value = this.fibre.uniforms.uTime.value = this.time;
    const servers = [...this.model.servers.values()];
    const load = servers.length ? Math.max(...servers.map((s) => s.cpu)) / 100 : 0;
    // Time runs faster under load, so the change has to be slow.
    u.uLoad.value = 0;
    u.uTrouble.value += (Math.min(1, this.model.failing() / 8 + (load > 0.95 ? 0.4 : 0)) - u.uTrouble.value) * ease;
    const { clientWidth: w, clientHeight: h } = this.canvas;
    this.spots.forEach((s, i) => {
      const at = (u.uSpot.value as THREE.Vector4[])[i];
      if (!s) { at.w = 0; return; }
      const p = this.model.programs.get(s.name);
      const recent = p ? p.recent.reduce((a, b) => a + b, 0) / 5 : 0;
      const bad = p ? p.failures.reduce((a, b) => a + b, 0) : 0;
      s.heat += ((p ? 0.12 + Math.min(0.88, Math.log10(1 + recent + p.open) * 0.52) : 0.02) - s.heat) * ease;
      s.bad += ((bad ? 1 : 0) - s.bad) * ease;
      at.set(s.direction.x, s.direction.y, s.direction.z, s.heat);
      u.uBad.value[i] = s.bad;
      this.point.copy(s.direction).applyAxisAngle(new THREE.Vector3(0, 1, 0), this.group.rotation.y);
      const front = this.point.dot(this.camera.position) / this.camera.position.length();
      this.point.multiplyScalar(1.3).project(this.camera);
      const x = (this.point.x * 0.5 + 0.5) * w, y = (0.5 - this.point.y * 0.5) * h;
      s.label.style.transform = `translate(${x.toFixed(1)}px, ${y.toFixed(1)}px) translate(-50%, -100%)`;
      s.label.style.opacity = String(Math.max(0, Math.min(1, (front + 0.05) * 4)));
      const text = !p ? 'quiet' : bad ? `${bad} failed` : `${recent < 10 ? recent.toFixed(1) : Math.round(recent)}/s`;
      if (s.state.textContent !== text) s.state.textContent = text;
      s.label.classList.toggle('bad', bad > 0);
    });
    this.composer.render(delta);
  }
}
