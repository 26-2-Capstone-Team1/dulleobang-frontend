// 둘러방 3D 뷰어 — three.js (+ 3DGS 를 받을 때만 @mkkellogg/gaussian-splats-3d)
// 방은 넷 중 하나로 그린다: ① 메시(room.glb · PLY · OBJ, AI 팀 export_space.py 결과) ② 3DGS ③ 점 ④ 벽 · 가구 치수로 만든 상자 모형.
// 좌표계: 미터, Y-up, 오른손 (ARKit 월드와 동일, glTF 와도 같음). yaw: +Y 축 기준 반시계(위에서 볼 때), 도(°).
// Swift → JS : window.DV.*        JS → Swift : webkit.messageHandlers.dulleobang.postMessage({ type, … })
// 충돌 판정은 Swift(CollisionChecker)가 한다. JS 는 렌더링·입력만 담당하고 결과 색만 받아서 칠한다.
import * as THREE from 'three';
import { OrbitControls } from 'three/addons/controls/OrbitControls.js';
import { GLTFLoader } from 'three/addons/loaders/GLTFLoader.js';
import { PLYLoader } from 'three/addons/loaders/PLYLoader.js';
import { CSS2DRenderer, CSS2DObject } from 'three/addons/renderers/CSS2DRenderer.js';

const post = window.__dvPost;
const EYE = 1.5, SNAP_POS = 0.05, D2R = Math.PI / 180;
const GREEN = 0x46d36a, RED = 0xff5a5a, GREY = 0xb0b0b0;
const OWN = { PERSONAL: RED, RENTAL_OPTION: GREEN };
const ownColor = (t) => OWN[t] ?? GREY;
const clamp = (v, a, b) => Math.min(Math.max(v, a), b);
const snap = (v, s) => Math.round(v / s) * s;
const fmtDims = (d) => `${d.width.toFixed(2)}×${d.depth.toFixed(2)}×${d.height.toFixed(2)}`;

// ---------------------------------------------------------------- renderer / scene
const stage = document.getElementById('stage');
const renderer = new THREE.WebGLRenderer({ antialias: false, powerPreference: 'high-performance' });
// 이 뷰어는 앱(아이폰 웹뷰)에서만 돈다. 화면 버퍼를 1.5배까지만 잡아 메모리를 아낀다 (2배 대비 약 44% 적음, AI 팀 요청 11.20)
renderer.setPixelRatio(Math.min(window.devicePixelRatio, 1.5));
renderer.setSize(innerWidth, innerHeight);
renderer.outputColorSpace = THREE.SRGBColorSpace;
// 평면에서 카메라가 천장 높이에 있거나 그보다 위면, 천장 12 cm 아래 수평면 위쪽을 그리지 않는다 (기울여도 천장이 방을 가리지 않게, 12.03).
// 늘 같은 평면 하나를 두고 높이만 바꾼다 (평면 수가 바뀌면 재질마다 셰이더를 다시 만든다)
const ceilingCut = new THREE.Plane(new THREE.Vector3(0, -1, 0), 1e6);
renderer.clippingPlanes = [ceilingCut];
stage.appendChild(renderer.domElement);
const cvs = renderer.domElement;

const labels = new CSS2DRenderer();
labels.setSize(innerWidth, innerHeight);
Object.assign(labels.domElement.style, { position: 'absolute', top: '0', left: '0', pointerEvents: 'none' });
stage.appendChild(labels.domElement);

const scene = new THREE.Scene();
scene.background = new THREE.Color(0x101214);
scene.add(new THREE.HemisphereLight(0xffffff, 0x444444, 2.2));
const sun = new THREE.DirectionalLight(0xffffff, 1.4);
sun.position.set(2, 6, 3);
scene.add(sun);

const camera = new THREE.PerspectiveCamera(65, innerWidth / innerHeight, 0.05, 100);
camera.position.set(0, EYE, 3);
const controls = new OrbitControls(camera, cvs);
Object.assign(controls, { enableDamping: true, enabled: false, minPolarAngle: 0, maxPolarAngle: 80 * D2R, minDistance: 1, maxDistance: 30 });

const world = new THREE.Group(), overlay = new THREE.Group(), furnGroup = new THREE.Group();
const scanGroup = new THREE.Group();   // 방 메시 + 방과 따로 온 가구 GLB (같은 방을 다시 열 때는 그대로 둔다)
scene.add(world, scanGroup, overlay, furnGroup);

let room = null;            // { floorY, ceilingY, bboxMin, bboxMax, walls, doors, windows }
let mode = 'walk';          // walk (1인칭) | overview (평면뷰: 위에서 내려다봄, 기울이면 입체)
let splat = null;
let overlayOn = true;
const objectViz = new Map(); // objectId → { lines, label }
const objectMeshes = new Map(); // objectId → 화면에 그린 가구 (상자 모형 또는 가구 GLB). setRemovedObjects 가 숨기고 보인다
const objectModels = new Map(); // objectId → { url, group } 방과 따로 온 가구 GLB (objects[].modelUrl)
let scan = null;                // 지금 떠 있는 방 메시 { url, root }
let sceneRemoved = new Set();   // 장면 파일에서 이미 빠져 있는 가구 (서버가 가구를 빼고 새로 만든 입주 예상 PLY · 장면)
// 지금 여는 장면이 앞 장면을 치울 때까지 (앱은 loadScene 바로 뒤에 가구를 넣는다: 먼저 끝난 가구를 장면 정리가 지우지 않게)
let sceneClear = Promise.resolve();
let loadGen = 0;                // loadScene 이 겹쳐 불렸을 때 늦게 끝난 쪽을 버리기 위한 번호
let sceneObjects = new Map();   // objectId → 지금 장면의 가구 정보 (가구 사진을 찍을 때 자리 · 크기)
let mirrors = [];               // 지금 장면의 거울 (Reflector)
let removedNow = new Set();     // 지금 화면에서 뺀 가구 (입주 예상 · 가구 빼기 미리보기)
const furn = new Map();      // furnitureId → { root, pad, lines, label, dims }
const furnLoading = new Map(); // furnitureId → 지금 불러오는 것의 표 (같은 가구를 연달아 넣거나, 불러오는 중에 빼면 앞의 것은 버린다)
let selected = null;

// ---------------------------------------------------------------- helpers
function lineMat(color, opacity = 0.9) {
  return new THREE.LineBasicMaterial({ color, transparent: true, opacity, depthTest: false });
}
function seg(a, b, color, opacity) {
  const l = new THREE.Line(new THREE.BufferGeometry().setFromPoints([a, b]), lineMat(color, opacity));
  l.renderOrder = 10;
  return l;
}
function box(d, color) {
  const l = new THREE.LineSegments(new THREE.EdgesGeometry(new THREE.BoxGeometry(d.width, d.height, d.depth)), lineMat(color));
  l.renderOrder = 10;
  return l;
}
function label(text, cls = '') {
  const el = document.createElement('div');
  el.className = 'lbl ' + cls;
  el.textContent = text;
  return new CSS2DObject(el);
}
const TEX_SLOTS = ['map', 'normalMap', 'roughnessMap', 'metalnessMap', 'aoMap', 'emissiveMap', 'alphaMap'];
function disposeMaterial(m) {
  if (!m) return;
  for (const k of TEX_SLOTS) {
    const t = m[k];
    if (!t) continue;
    try { t.source?.data?.close?.(); } catch (_) {}     // ImageBitmap 은 바로 닫아야 큰 텍스처 메모리가 풀린다
    t.dispose?.();
  }
  m.dispose?.();
}
function disposeTree(o) {
  o.traverse((c) => {
    c.geometry?.dispose?.();
    const m = c.material;
    if (Array.isArray(m)) m.forEach(disposeMaterial); else disposeMaterial(m);
  });
}
function removeLabels(o) {
  o.traverse((c) => { if (c.isCSS2DObject && c.element.parentNode) c.element.parentNode.removeChild(c.element); });
}
function clearGroup(g) {
  removeLabels(g);
  while (g.children.length) {
    const c = g.children[0];
    g.remove(c);
    if (c !== splat) disposeTree(c);
  }
}
function roomCenter() {
  return new THREE.Vector3((room.bboxMin.x + room.bboxMax.x) / 2, room.floorY, (room.bboxMin.z + room.bboxMax.z) / 2);
}

// 방 바닥 윤곽: RoomPlan 벽선 끝점의 볼록 껍질 (x, z), 반시계. 카메라가 방 밖으로 나가지 않게 쓴다 (사용자 12.03).
// 벽선이 방을 거의 두르지 못하면(벽선 길이가 껍질 둘레의 75% 미만) 윤곽으로 쓰지 않는다 (null → 방 범위 상자)
function roomHull() {
  if (!room) return null;
  if (room._hull !== undefined) return room._hull;
  const walls = room.walls || [];
  let hull = null;
  if (walls.length >= 3) {
    const pts = [];
    let len = 0;
    for (const w of walls) {
      pts.push([w.from[0], w.from[1]], [w.to[0], w.to[1]]);
      len += Math.hypot(w.to[0] - w.from[0], w.to[1] - w.from[1]);
    }
    const h = convexHull(pts);
    let per = 0;
    for (let i = 0; i < h.length; i++) { const a = h[i], b = h[(i + 1) % h.length]; per += Math.hypot(b[0] - a[0], b[1] - a[1]); }
    if (h.length >= 3 && per > 0 && len >= per * 0.75) hull = h;
  }
  room._hull = hull;
  return hull;
}
function convexHull(pts) {                       // 단조 사슬. (x, z) 평면에서 반시계 → 안쪽은 변의 왼쪽
  const p = pts.slice().sort((a, b) => a[0] - b[0] || a[1] - b[1]);
  if (p.length < 3) return p;
  const cross = (o, a, b) => (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]);
  const lower = [], upper = [];
  for (const q of p) {
    while (lower.length >= 2 && cross(lower[lower.length - 2], lower[lower.length - 1], q) <= 0) lower.pop();
    lower.push(q);
  }
  for (let i = p.length - 1; i >= 0; i--) {
    const q = p[i];
    while (upper.length >= 2 && cross(upper[upper.length - 2], upper[upper.length - 1], q) <= 0) upper.pop();
    upper.push(q);
  }
  upper.pop(); lower.pop();
  return lower.concat(upper);
}
// (x, z) 에서 방 바닥 윤곽까지 안쪽으로 잰 거리 (m). 밖이면 음수. 윤곽이 없으면 방 범위 상자로 잰다
function insideDist(x, z) {
  const h = roomHull();
  if (!h) return Math.min(x - room.bboxMin.x, room.bboxMax.x - x, z - room.bboxMin.z, room.bboxMax.z - z);
  let d = Infinity;
  for (let i = 0; i < h.length; i++) {
    const a = h[i], b = h[(i + 1) % h.length], ex = b[0] - a[0], ez = b[1] - a[1], l = Math.hypot(ex, ez);
    if (l > 1e-9) d = Math.min(d, ((x - a[0]) * -ez + (z - a[1]) * ex) / l);
  }
  return d;
}
// (x, z) 에서 가장 가까운 RoomPlan 벽선까지 거리 (m)
function wallLineDist(x, z) {
  let d = Infinity;
  for (const w of room.walls || []) {
    const ax = w.from[0], az = w.from[1], ex = w.to[0] - ax, ez = w.to[1] - az, l2 = ex * ex + ez * ez;
    const f = l2 > 1e-12 ? clamp(((x - ax) * ex + (z - az) * ez) / l2, 0, 1) : 0;
    d = Math.min(d, Math.hypot(x - ax - ex * f, z - az - ez * f));
  }
  return d;
}
// 윤곽 안을 벽선으로 나눈 10 cm 칸 묶음. 가장 큰 묶음이 아니면서 벽선 없는 윤곽 변에 닿는 묶음은 방 밖으로 본다
// (L자 방에서 볼록 껍질은 덮지만 방이 아닌 패인 자리). 벽선으로만 둘러싸인 다른 묶음(칸막이 너머)은 방으로 둔다 (사용자 12.03)
function roomCells() {
  if (room._cells !== undefined) return room._cells;
  let g = null;
  if (roomHull()) {
    const C = 0.1, x0 = room.bboxMin.x, z0 = room.bboxMin.z;
    const nx = Math.max(1, Math.ceil((room.bboxMax.x - x0) / C)), nz = Math.max(1, Math.ceil((room.bboxMax.z - z0) / C)), n = nx * nz;
    const ins = new Float32Array(n), wd = new Float32Array(n), comp = new Int32Array(n).fill(-1);
    for (let k = 0; k < n; k++) {
      const x = x0 + (k % nx + 0.5) * C, z = z0 + (Math.floor(k / nx) + 0.5) * C;
      ins[k] = insideDist(x, z); wd[k] = wallLineDist(x, z);
    }
    const open = (k) => ins[k] > 0 && wd[k] > C * 0.75;
    const size = [], edge = [];
    for (let k0 = 0; k0 < n; k0++) {
      if (comp[k0] >= 0 || !open(k0)) continue;
      const id = size.length, stack = [k0];
      let cnt = 0, touch = false;
      comp[k0] = id;
      while (stack.length) {
        const k = stack.pop(), i = k % nx;
        cnt++;
        if (ins[k] < 0.2 && wd[k] > ins[k] + 0.1) touch = true;          // 벽선 없는 윤곽 변 가까이
        const nb = [i > 0 ? k - 1 : -1, i < nx - 1 ? k + 1 : -1, k >= nx ? k - nx : -1, k + nx < n ? k + nx : -1];
        for (const q of nb) if (q >= 0 && comp[q] < 0 && open(q)) { comp[q] = id; stack.push(q); }
      }
      size.push(cnt); edge.push(touch);
    }
    let main = 0;
    for (let i = 1; i < size.length; i++) if (size[i] > size[main]) main = i;
    const out = size.map((_, i) => i !== main && edge[i]);
    if (out.some(Boolean)) g = { x0, z0, C, nx, nz, comp, out };
  }
  room._cells = g;
  return g;
}
function offRoom(x, z) {                          // 볼록 껍질 안이지만 방이 아닌 패인 자리
  const g = roomCells();
  if (!g) return false;
  const i = Math.floor((x - g.x0) / g.C), j = Math.floor((z - g.z0) / g.C);
  if (i < 0 || j < 0 || i >= g.nx || j >= g.nz) return false;
  const c = g.comp[j * g.nx + i];
  return c >= 0 && g.out[c];
}
// 방 안쪽 여유 (m): 윤곽 안쪽 거리와 벽선까지 거리 중 작은 쪽. 방 밖이면 0 이하
function roomClear(x, z) {
  if (offRoom(x, z)) return -1;
  return Math.min(insideDist(x, z), wallLineDist(x, z));
}
// (ax, az) 에서 (bx, bz) 쪽으로 곧게 가며 여유가 m 이상인 마지막 비율 (0~1). 벽선을 넘거나 벽에 m 보다 다가가지 않는다
function clearRun(ax, az, bx, bz, m) {
  const dx = bx - ax, dz = bz - az, L = Math.hypot(dx, dz);
  if (L < 1e-9) return 1;
  const n = Math.ceil(L / 0.03);
  let lo = 0;
  for (let k = 1; k <= n; k++) {
    const f = k / n;
    if (roomClear(ax + dx * f, az + dz * f) < m) {
      let hi = f;
      for (let i = 0; i < 12; i++) {
        const mid = (lo + hi) / 2;
        if (roomClear(ax + dx * mid, az + dz * mid) >= m) lo = mid; else hi = mid;
      }
      return lo;
    }
    lo = f;
  }
  return 1;
}

// ---------------------------------------------------------------- scene loading
async function loadScene(p) {
  const gen = ++loadGen;
  const stale = () => gen !== loadGen;
  // 앱이 준 이 장면의 표: 이 장면의 이벤트(진행 · 실패 · 완료 · 범위)에 붙여 돌려준다. 앱은 앞 장면에서 늦게 온 것을 버린다
  // (stale() 은 다음 loadScene 이 돈 뒤에만 막는다: 그 직전에 보낸 앞 장면의 실패는 앱이 새 장면을 보낸 뒤에 받을 수 있다)
  const tok = typeof p.token === 'number' ? { token: p.token } : {};
  let cleared;
  sceneClear = new Promise((r) => { cleared = r; });
  try {
    const want = await sceneSource(p);                  // { kind: 'mesh' | 'splat' | 'points' | 'blockout', url }
    if (stale()) return;
    const keep = (want.kind === 'mesh' || want.kind === 'points') && !!scan && scan.url === want.url;   // 같은 방 메시 · 점구름은 다시 읽지 않는다 (지금 모습 ↔ 입주 예상)
    clearAll(keep);
    room = p.room;
    cleared();
    sceneRemoved = new Set(p.sceneRemoved || []);
    const models = p.objectModels || {};                 // objectId → 방과 따로 온 가구 GLB 주소 (앱이 내려받아 둔 것)
    const objects = (p.objects || []).map((o) => (o.modelUrl || !models[o.objectId] ? o : { ...o, modelUrl: models[o.objectId] }));
    const removed = new Set(p.removed || []), glassList = p.glass || [];
    sceneObjects = new Map(objects.map((o) => [o.objectId, o]));
    removedNow = new Set(removed);
    const progress = (ev) => { if (ev?.total) post({ type: 'progress', value: ev.loaded / ev.total, ...tok }); };
    if (want.kind === 'splat') {
      const GS = await import('@mkkellogg/gaussian-splats-3d');
      // WKWebView 는 cross-origin isolation 이 아니므로 SharedArrayBuffer 를 쓰지 않는다
      const viewer = new GS.DropInViewer({ sharedMemoryForWorkers: false, gpuAcceleratedSort: false, dynamicScene: false });
      await viewer.addSplatScene(want.url, {
        showLoadingUI: false, progressiveLoad: false, splatAlphaRemovalThreshold: 5,
        onProgress: (pct) => post({ type: 'progress', value: (Number(pct) || 0) / 100, ...tok }),
      });
      if (stale()) { try { viewer.dispose?.(); } catch (_) {} return; }
      splat = viewer;
      world.add(splat);
    } else if (want.kind === 'mesh' || want.kind === 'points') {
      if (!keep) {
        let root;
        try {
          root = await loadScan(want.url, progress);
        } catch (e) {
          // 방 메시를 못 읽음 (파일이 깨졌거나 너무 커서 메모리가 모자람) → 앱이 점구름(pointsUri)이 있으면 그것으로 다시 연다
          if (want.kind === 'mesh') { if (!stale()) post({ type: 'meshFailed', message: String(e?.message || e), ...tok }); return; }
          throw e;
        }
        if (stale()) { disposeTree(root); return; }
        scanGroup.add(root);
        scan = { url: want.url, root };
      }
    } else {
      // 스캔 파일 없이 벽·문·창·가구 정보만 있을 때 (데모 데이터 · RoomPlan 구조만 올라온 매물)
      buildBlockout(objects, removed, glassList);
    }
    if (!(await loadObjectModels(objects, removed, p.objectFrame, stale))) return;
    if (room.hasGeometry === false) adoptScanBounds(tok);
    prepareScanMask(objects);
    applyScanMask(scanHiddenIds(removed));
    buildWalkGrid(objects);
    if (!objects.length) post({ type: 'scanSurfaces', boxes: scanBoxes || [], ...tok });
    fp.passedTwoM = false;
    updatePointSize();
    buildGlass(glassList);
    await buildMirrors(p.mirrors || []);
    if (stale()) return;
    buildOverlay(objects, removed, glassList);
    setOverlay(overlayOn);
    setMode(mode, true);
    post({ type: 'loaded', ...tok });
  } catch (e) {
    if (!stale()) post({ type: 'error', message: '3D 장면 로딩 실패: ' + (e?.message || e), ...tok });
  } finally {
    cleared();                                // (일찍 끝나도 기다리는 가구가 멈추지 않게)
  }
}

function clearAll(keepScan = false) {
  for (const id of [...furn.keys()]) removeFurniture(id, false);
  // (불러오는 중인 가구는 여기서 버리지 않는다: 앱이 새 장면을 열자마자 넣은 가구일 수 있다. 앞 장면에서 시작한 것은
  //  addFurniture 가 장면 번호(loadGen)로 걸러 낸다)
  clearGroup(overlay);
  disposeMirrors();
  clearGroup(world);
  objectViz.clear();
  objectMeshes.clear();
  if (splat) { try { splat.dispose?.(); } catch (_) {} splat = null; }
  if (!keepScan) {
    clearGroup(scanGroup);
    objectModels.clear();
    scan = null;
  }
}

// ---------------------------------------------------------------- scan mesh (방 메시 · 가구 GLB)
// AI 팀 파이프라인(메시 전용)의 앱용 결과: ARKit 좌표의 room.glb + 가구별 GLB + 유리 + space.json.
// 서버가 예전 자리(3dgsUri · pointsUri)에 메시를 넣어 줘도 열리게, 파일 종류는 확장자와 PLY 머리말로 정한다.
function urlExt(url) {
  const name = String(url).split(/[?#]/)[0].split('/').pop() || '';
  const i = name.lastIndexOf('.');
  return i < 0 ? '' : name.slice(i + 1).toLowerCase();
}
const MESH_EXT = new Set(['glb', 'gltf', 'obj']), SPLAT_EXT = new Set(['splat', 'ksplat', 'spz']);

// PLY 는 셋 다 될 수 있다: 면이 있으면 메시, 가우시안 속성이 있으면 3DGS, 아니면 점. 머리말만 읽고 끊는다
async function plyKind(url) {
  const res = await fetch(url);
  if (!res.body?.getReader) return null;
  const reader = res.body.getReader(), dec = new TextDecoder('latin1');
  let head = '';
  while (head.length < 65536) {
    const { done, value } = await reader.read();
    if (done) break;
    head += dec.decode(value, { stream: true });
    if (head.includes('end_header')) break;
  }
  try { await reader.cancel(); } catch (_) {}
  const faces = /element\s+face\s+(\d+)/.exec(head);
  if (faces && Number(faces[1]) > 0) return 'mesh';
  if (/property\s+\w+\s+(f_dc_0|scale_0|rot_0)\b/.test(head)) return 'splat';
  return 'points';
}

async function sceneSource(p) {
  if (p.meshUrl) return { kind: 'mesh', url: p.meshUrl };
  for (const [url, hint] of [[p.splatUrl, 'splat'], [p.pointsUrl, 'points']]) {
    if (!url) continue;
    const ext = urlExt(url);
    if (MESH_EXT.has(ext)) return { kind: 'mesh', url };
    if (SPLAT_EXT.has(ext)) return { kind: 'splat', url };
    if (ext === 'ply' && hint === 'splat') {
      let kind = null;
      try { kind = await plyKind(url); } catch (_) {}
      return { kind: kind ?? hint, url };
    }
    return { kind: hint, url };          // 점 PLY 에 면이 있으면 loadScan 이 메시로 그린다
  }
  return { kind: 'blockout', url: null };
}

let sceneGltf = null;
// 압축된 GLB(EXT_meshopt_compression · KHR_draco_mesh_compression · KHR_texture_basisu = KTX2 텍스처)도 열 수 있게
// 디코더를 붙인 로더 (처음 쓸 때 한 번 만든다)
async function gltfLoaderWithDecoders() {
  if (sceneGltf) return sceneGltf;
  const loader = new GLTFLoader();
  try {
    const { MeshoptDecoder } = await import('three/addons/libs/meshopt_decoder.module.js');
    loader.setMeshoptDecoder(MeshoptDecoder);
  } catch (_) {}
  try {
    const { DRACOLoader } = await import('three/addons/loaders/DRACOLoader.js');
    const draco = new DRACOLoader();
    draco.setDecoderPath(new URL('../libs/draco/gltf/', import.meta.resolve('three/addons/loaders/DRACOLoader.js')).href);
    loader.setDRACOLoader(draco);
  } catch (_) {}
  // KTX2(Basis) 텍스처: GPU 압축 그대로 올려서 같은 해상도에서도 메모리가 크게 준다 (AI 팀 폰용 메시, 11.20).
  // 이 기기 GPU 가 받는 압축 형식(아이폰은 ETC2 · ASTC, PC 는 BC)을 detectSupport 가 고르고, 트랜스코더는 앱 번들 vendor/basis/ 것을 쓴다
  try {
    const { KTX2Loader } = await import('three/addons/loaders/KTX2Loader.js');
    // 트랜스코더 워커는 하나만 (기본 4개). 워커마다 wasm 메모리를 따로 잡고 놓지 않아서, 폰에서는 한 장씩 푸는 편이 안전하다
    const ktx2 = new KTX2Loader().setWorkerLimit(1);
    ktx2.setTranscoderPath(await basisTranscoderPath());
    ktx2.detectSupport(renderer);
    loader.setKTX2Loader(ktx2);
  } catch (e) {
    console.warn('KTX2 로더를 준비하지 못했습니다 (KTX2 텍스처 메시는 열리지 않음)', e?.message || e);
  }
  sceneGltf = loader;
  return loader;
}

// Basis 트랜스코더(basis_transcoder.js · .wasm) 위치: 앱 번들의 vendor/basis/ (CDN 없이도 열리게). 없으면 three 를 받은 곳(CDN)의 것.
// 트랜스코더는 KTX2Loader 와 같은 three 버전(r170)이어야 한다
async function basisTranscoderPath() {
  const local = new URL('./vendor/basis/', location.href).href;
  try {
    const r = await fetch(local + 'basis_transcoder.js', { method: 'HEAD' });
    if (r.ok) return local;
  } catch (_) {}
  return new URL('../libs/basis/', import.meta.resolve('three/addons/loaders/KTX2Loader.js')).href;
}

// 텍스처를 이 기기의 한도(maxTextureSize)에 맞춘다. 보통 그림(JPEG · PNG)은 three.js 가 GPU 에 올릴 때 한도까지 줄이지만,
// 압축 텍스처(KTX2)는 줄일 수 없어서 한도 안에 드는 밉맵부터 쓴다. 맞는 밉맵이 없으면 이 메시는 열 수 없다고 알린다
// (→ 앱이 다음 메시 · 점구름으로 넘어간다). window.__dvMaxTextureSize 는 시험용으로 한도를 낮춰 볼 때만 쓴다
function maxTextureSize() { return window.__dvMaxTextureSize || renderer.capabilities.maxTextureSize; }
function fitTexture(t) {
  const mips = t?.mipmaps;
  if (!t || !(t.isCompressedTexture || t.isDataTexture) || !mips?.length) return;
  const max = maxTextureSize();
  if (mips[0].width <= max && mips[0].height <= max) return;
  // 블록 압축 중 PC 의 BC 형식은 맨 위 단계의 가로 · 세로가 4의 배수여야 GPU 에 올라간다 → 어느 기기에서든 되게, 한도 안에 들고 4의 배수인 단계부터 쓴다.
  // (텍스처를 2의 거듭제곱 크기로 만들면 어느 단계든 맞는다. 3500 처럼 아니면 줄일 단계가 없을 수 있다)
  const i = mips.findIndex((m) => m.width <= max && m.height <= max && m.width % 4 === 0 && m.height % 4 === 0);
  if (i < 0) throw new Error(`텍스처 ${mips[0].width}×${mips[0].height} 가 이 기기 한도 ${max} 보다 크고, 줄여 올릴 밉맵 단계가 없습니다`);
  mips.splice(0, i);
  t.image = { ...t.image, width: mips[0].width, height: mips[0].height };
  t.needsUpdate = true;
  console.warn(`압축 텍스처를 기기 한도 ${max} 에 맞춰 밉맵 ${i}단계 낮춰 올립니다`);
}

// 스캔으로 만든 메시(방 · 가구)는 사진 색에 그 방의 빛이 이미 들어 있어서 조명을 다시 입히지 않는다(unlit).
// 색 정보(텍스처 · 꼭짓점 색)가 없는 메시만 조명을 받게 둔다. 실내에서 보므로 면의 앞뒤를 모두 그린다
function prepareScan(root) {
  root.traverse((c) => {
    if (!c.isMesh) return;
    const g = c.geometry, hasColor = g.hasAttribute('color');
    const convert = (m) => {
      for (const k of TEX_SLOTS) fitTexture(m[k]);
      if (m.map || hasColor) {
        const b = new THREE.MeshBasicMaterial({
          map: m.map ?? null, color: m.color ? m.color.clone() : new THREE.Color(0xffffff), vertexColors: hasColor,
          side: THREE.DoubleSide, transparent: !!m.transparent, opacity: m.opacity ?? 1, alphaTest: m.alphaTest ?? 0,
        });
        b.name = m.name;
        m.dispose?.();                               // 텍스처는 새 재질이 이어 쓴다
        return b;
      }
      if (!g.hasAttribute('normal')) g.computeVertexNormals();
      m.side = THREE.DoubleSide;
      return m;
    };
    c.material = Array.isArray(c.material) ? c.material.map(convert) : convert(c.material);
  });
  return root;
}

async function loadScan(url, onProgress) {
  const ext = urlExt(url);
  if (ext === 'glb' || ext === 'gltf') {
    const gltf = await (await gltfLoaderWithDecoders()).loadAsync(url, onProgress);
    return prepareScan(gltf.scene);
  }
  if (ext === 'obj') {
    const { OBJLoader } = await import('three/addons/loaders/OBJLoader.js');
    return prepareScan(await new OBJLoader().loadAsync(url, onProgress));
  }
  const geo = await new PLYLoader().loadAsync(url, onProgress);
  if (geo.index && geo.index.count >= 3) {             // 면이 있는 PLY = 메시 (TSDF · Poisson 결과)
    return prepareScan(new THREE.Mesh(geo, stdMat(0xd9d6d0)));
  }
  const pts = new THREE.Points(geo, new THREE.PointsMaterial({ size: 0.012, sizeAttenuation: true, vertexColors: geo.hasAttribute('color') }));
  pts.userData.footprint = pointFootprint(geo);
  return pts;
}

// 점 하나가 덮을 실제 지름(m). 점구름 껍데기 넓이 ÷ 점 수로 평균 간격을 잡고 그 2.6배로 한다 (점이 무작위로 뿌려져 있어도 빈틈이 거의 안 보이는 크기. 1.8배는 벽에 검은 점이 보였고, 2.2배 0.6% · 2.6배 0.16% 가 빈틈).
// 창밖으로 튄 점 때문에 범위가 부풀지 않게 2~98% 범위로 잰다
function pointFootprint(geo) {
  const pos = geo.getAttribute('position'), n = pos.count;
  if (n < 10) return 0.012;
  const step = Math.max(1, Math.floor(n / 20000)), xs = [], ys = [], zs = [];
  for (let i = 0; i < n; i += step) { xs.push(pos.getX(i)); ys.push(pos.getY(i)); zs.push(pos.getZ(i)); }
  const span = (a) => { a.sort((u, v) => u - v); return a[Math.floor(a.length * 0.98)] - a[Math.floor(a.length * 0.02)]; };
  const w = span(xs), h = span(ys), d = span(zs);
  const area = 2 * (w * d + w * h + d * h);
  return clamp(2.6 * Math.sqrt(area / n), 0.006, 0.05);
}

// three.js 의 점 크기는 화면 각도(fov)를 모르므로 지금 fov 에 맞춰 실제 지름이 되게 고친다 (확대해도 빈틈이 안 생기게)
function updatePointSize() {
  const pts = scan?.root;
  if (!pts?.isPoints || !pts.userData.footprint) return;
  pts.material.size = pts.userData.footprint / Math.tan((camera.fov * D2R) / 2);
}

// ---------------------------------------------------------------- 스캔 속 가구 가리기 (점구름 · 방 메시 공통)
// 백엔드는 AI 의 방 GLB 를 색 점구름(PLY)으로 바꿔 pointsUri 로 보내고(2026.11.18 문서), 원본 room.glb 와 가구별 GLB 도
// meshUri · objects[].modelUri 로 붙이기로 했다(11.19 답변). 점구름에는 가구가 들어 있고, room.glb 에도 가구가 남아 있을 수 있다. 그래서 스캔(점 · 삼각형) 중
//   ① 따로 온 가구 GLB 가 떠 있는 가구의 상자 안 → 늘 숨긴다 (가구 GLB 와 겹쳐 두 겹으로 보이지 않게)
//   ② ‘가구 빼 보기’ 미리보기 · 입주 예상에서 뺀 가구의 상자 안 → 숨긴다
// 상자는 4 cm 넉넉히 잡고, 바닥 · 천장 · 벽에 붙은 3 cm 띠는 남겨 구멍이 덜 나게 한다. 여러 상자에 들면 가장 작은 상자(책상 밑 의자)의 것으로 본다.
// 빈자리를 채우지는 않는다 (가구 밑은 비어 보인다). 삼각형은 무게중심이 상자 안이면 그 가구 것으로 본다.
const MASK_MARGIN = 0.04, SURFACE_KEEP = 0.03;

function maskKey(objects) {
  const r = room || {};
  return JSON.stringify([r.floorY, r.ceilingY, r.walls, objects.map((o) => [o.objectId, o.position, o.rotation?.yaw, o.dimensions])]);
}

function distToWalls(x, z, walls) {
  let best = Infinity;
  for (const w of walls) {
    const ax = w.from[0], az = w.from[1], bx = w.to[0], bz = w.to[1], dx = bx - ax, dz = bz - az;
    const len2 = dx * dx + dz * dz;
    const t = len2 > 1e-9 ? clamp(((x - ax) * dx + (z - az) * dz) / len2, 0, 1) : 0;
    best = Math.min(best, Math.hypot(x - (ax + t * dx), z - (az + t * dz)));
  }
  return best;
}

// 가구 상자들 → test(x, y, z, n) = 그 자리가 드는 상자 번호 (-1 = 가구 아님 · 바닥 · 벽 · 천장 띠).
// n = 면의 법선 [x, y, z](메시만, 점은 없음). 메시는 바닥 띠 안에서 위를 향한 면(바닥)만 남긴다(가구 밑면 · 옆면 아랫단은 가구).
// 벽은 점 · 면 모두 RoomPlan 벽선에서 3 cm 띠를 남긴다. (벽과 나란한 면을 10 cm 까지 남기면 벽에 붙은 침대 머리판 앞면 같은 가구 면이 남아서 쓰지 않음)
function boxTester(objects) {
  const boxes = objects.map((o) => {
    const d = o.dimensions, yaw = (o.rotation?.yaw ?? 0) * D2R;
    return { id: o.objectId, x: o.position.x, z: o.position.z, cos: Math.cos(yaw), sin: Math.sin(yaw),
             hx: d.width / 2 + MASK_MARGIN, hz: d.depth / 2 + MASK_MARGIN,
             y0: o.position.y - d.height / 2 - MASK_MARGIN, y1: o.position.y + d.height / 2 + MASK_MARGIN,
             vol: d.width * d.depth * d.height };
  }).sort((a, b) => a.vol - b.vol);
  const ids = boxes.map((b) => b.id);
  if (!boxes.length || !room) return { ids, test: () => -1, near: () => false };
  const reach = (b) => Math.hypot(b.hx, b.hz);
  const lo = { x: Math.min(...boxes.map((b) => b.x - reach(b))), z: Math.min(...boxes.map((b) => b.z - reach(b))), y: Math.min(...boxes.map((b) => b.y0)) };
  const hi = { x: Math.max(...boxes.map((b) => b.x + reach(b))), z: Math.max(...boxes.map((b) => b.z + reach(b))), y: Math.max(...boxes.map((b) => b.y1)) };
  const yMin = room.floorY + SURFACE_KEEP, yMax = room.ceilingY - SURFACE_KEEP, walls = room.walls || [];
  const test = (x, y, z, n) => {
    if (x < lo.x || x > hi.x || z < lo.z || z > hi.z || y < lo.y || y > hi.y || y > yMax) return -1;
    if (y < yMin && (!n || n[1] > 0.7)) return -1;
    for (let k = 0; k < boxes.length; k++) {
      const b = boxes[k];
      if (y < b.y0 || y > b.y1) continue;
      const dx = x - b.x, dz = z - b.z;
      if (Math.abs(b.cos * dx - b.sin * dz) > b.hx || Math.abs(b.sin * dx + b.cos * dz) > b.hz) continue;
      if (walls.length && distToWalls(x, z, walls) < SURFACE_KEEP) return -1;      // 벽에 붙은 점 · 면은 벽으로 본다
      return k;
    }
    return -1;
  };
  const near = (x, y, z) => x >= lo.x && x <= hi.x && z >= lo.z && z <= hi.z && y >= lo.y && y <= hi.y;   // 어느 상자 근처도 아니면 바로 건너뛴다
  return { ids, test, near };
}

// 점 · 삼각형마다 어느 가구 상자에 드는지 한 번 계산해 둔다 (50만 점 · 가구 열 개 남짓이면 수십 ms). 가구 정보가 같으면 다시 하지 않는다
function prepareScanMask(objects) {
  const root = scan?.root;
  if (!root || !room) return;
  const key = maskKey(objects);
  if (root.userData.maskKey === key) return;
  const t0 = performance.now();
  const tester = boxTester(objects);
  root.userData.maskKey = key;
  root.userData.maskIds = tester.ids;
  root.userData.hiddenKey = null;
  if (root.isPoints) preparePointsMask(root, tester.test);
  else {
    root.updateWorldMatrix(true, true);
    root.traverse((c) => { if (c.isMesh) prepareMeshMask(c, tester); });
  }
  root.userData.maskMs = Math.round(performance.now() - t0);
}

function preparePointsMask(pts, test) {
  const geo = pts.geometry, pos = geo.getAttribute('position'), nor = geo.getAttribute('normal'), n = pos.count;
  const owner = new Int16Array(n);
  for (let i = 0; i < n; i++) owner[i] = test(pos.getX(i), pos.getY(i), pos.getZ(i), nor ? [nor.getX(i), nor.getY(i), nor.getZ(i)] : null);   // 점에 법선이 있으면 메시처럼 판단
  // 보이는 점만 앞으로 모아 그리게 인덱스를 한 번 만들어 둔다 (다시 만들지 않고 내용만 바꿔 GPU 메모리가 늘지 않게)
  if (!geo.index || geo.index.count !== n) {
    geo.setIndex(new THREE.BufferAttribute(new Uint32Array(n), 1).setUsage(THREE.DynamicDrawUsage));
  }
  pts.userData.mask = { owner, hidden: 0 };
}

// 메시: 가구 상자 안 삼각형을 인덱스 뒤쪽으로 모아 두고(원래 순서는 그림에 상관없다), 숨길 때는 그리는 범위만 줄인다.
// 큰 방 메시(삼각형 190만 개)에서도 인덱스를 통째로 복사하지 않게 상자 안 삼각형만 따로 들고 있는다
function prepareMeshMask(mesh, { test, near }) {
  const geo = mesh.geometry, pos = geo.getAttribute('position');
  if (!pos || geo.groups.length > 1) return;            // 재질이 여러 묶음인 메시는 건너뛴다 (GLB 는 재질마다 메시가 따로 온다)
  if (!geo.index) {
    const n = pos.count, arr = n > 65535 ? new Uint32Array(n) : new Uint16Array(n);
    for (let i = 0; i < n; i++) arr[i] = i;
    geo.setIndex(new THREE.BufferAttribute(arr, 1));
  }
  const idx = geo.index.array, old = mesh.userData.mask;
  if (old) idx.set(old.ownedTris, old.unowned * 3);      // 예전에 나눠 둔 것을 원래 목록으로 되돌린 뒤 다시 나눈다
  const T = Math.floor(idx.length / 3), e = mesh.matrixWorld.elements;
  const owner = new Int16Array(T);
  let O = 0;
  // 큰 방 메시(삼각형 수백만 개)를 빨리 돌게: 위치 배열을 바로 읽고, 무게중심이 어느 가구 상자 근처도 아니면 법선은 계산하지 않는다
  const flat = !pos.isInterleavedBufferAttribute && !pos.normalized && pos.itemSize === 3 ? pos.array : null;
  const gx = flat ? (i) => flat[3 * i] : (i) => pos.getX(i), gy = flat ? (i) => flat[3 * i + 1] : (i) => pos.getY(i), gz = flat ? (i) => flat[3 * i + 2] : (i) => pos.getZ(i);
  for (let t = 0; t < T; t++) {
    const a = idx[3 * t], b = idx[3 * t + 1], c = idx[3 * t + 2];
    const ax = gx(a), ay = gy(a), az = gz(a), bx = gx(b), by = gy(b), bz = gz(b), cx = gx(c), cy = gy(c), cz = gz(c);
    const mx = (ax + bx + cx) / 3, my = (ay + by + cy) / 3, mz = (az + bz + cz) / 3;
    const wx = e[0] * mx + e[4] * my + e[8] * mz + e[12], wy = e[1] * mx + e[5] * my + e[9] * mz + e[13], wz = e[2] * mx + e[6] * my + e[10] * mz + e[14];
    if (!near(wx, wy, wz)) { owner[t] = -1; continue; }
    // 면의 법선(방 좌표의 위쪽 성분). 회전 · 크기 변환은 대개 균일해서 꼭짓점을 옮긴 뒤 외적한 것과 같다
    const ux = bx - ax, uy = by - ay, uz = bz - az, vx = cx - ax, vy = cy - ay, vz = cz - az;
    const lx = uy * vz - uz * vy, ly = uz * vx - ux * vz, lz = ux * vy - uy * vx;
    const nx = e[0] * lx + e[4] * ly + e[8] * lz, ny = e[1] * lx + e[5] * ly + e[9] * lz, nz = e[2] * lx + e[6] * ly + e[10] * lz;
    const nl = Math.hypot(nx, ny, nz);
    const k = test(wx, wy, wz, nl > 1e-12 ? [nx / nl, ny / nl, nz / nl] : [0, 1, 0]);
    owner[t] = k;
    if (k >= 0) O++;
  }
  if (!O) {
    mesh.userData.mask = null;
    geo.setDrawRange(0, Infinity);
    if (old) { geo.index.clearUpdateRanges?.(); geo.index.needsUpdate = true; }
    return;
  }
  const ownedTris = new idx.constructor(O * 3), ownedOwner = new Int16Array(O);
  let o = 0, w = 0;
  for (let t = 0; t < T; t++) {
    if (owner[t] >= 0) {
      ownedTris[3 * o] = idx[3 * t]; ownedTris[3 * o + 1] = idx[3 * t + 1]; ownedTris[3 * o + 2] = idx[3 * t + 2];
      ownedOwner[o++] = owner[t];
    } else {
      if (w !== t) { idx[3 * w] = idx[3 * t]; idx[3 * w + 1] = idx[3 * t + 1]; idx[3 * w + 2] = idx[3 * t + 2]; }
      w++;
    }
  }
  idx.set(ownedTris, w * 3);
  geo.index.clearUpdateRanges?.();
  geo.index.needsUpdate = true;
  // 순서를 통째로 바꿨으니 다음 그리기 전까지는 인덱스 전체를 GPU 로 보내야 한다(synced = false).
  // 방 메시는 가구 GLB 를 받는 동안 이미 한 번 그려져서 GPU 에 원래 순서가 올라가 있다. 이때 뒤쪽만 보내면
  // 앞쪽이 옛 순서로 남아 삼각형 수천 개가 빠지고 배경색 구멍(검은 조각)으로 보인다 (실서버 room.glb + 가구 GLB, 11.19)
  mesh.userData.mask = { unowned: w, ownedTris, ownedOwner, hidden: 0, synced: false };
  if (!mesh.userData.maskSyncHook) {
    mesh.userData.maskSyncHook = true;
    const after = mesh.onAfterRender;                    // 그렸다 = 그 전에 바뀐 인덱스가 GPU 에 올라갔다
    mesh.onAfterRender = function (...args) {
      const mk = this.userData.mask;
      if (mk) mk.synced = true;
      return after.apply(this, args);
    };
  }
}

function applyPointsMask(pts, hide) {
  const m = pts.userData.mask;
  if (!m) return;
  const geo = pts.geometry, idx = geo.index.array, owner = m.owner;
  let c = 0;
  for (let i = 0; i < owner.length; i++) { const k = owner[i]; if (k < 0 || !hide[k]) idx[c++] = i; }
  geo.index.needsUpdate = true;
  geo.setDrawRange(0, c);
  m.hidden = owner.length - c;
}

function applyMeshMask(mesh, hide) {
  const m = mesh.userData.mask;
  if (!m) return;
  const geo = mesh.geometry, idx = geo.index.array, tris = m.ownedTris, own = m.ownedOwner;
  let w = m.unowned;
  for (let o = 0; o < own.length; o++) {
    if (hide[own[o]]) continue;
    idx[3 * w] = tris[3 * o]; idx[3 * w + 1] = tris[3 * o + 1]; idx[3 * w + 2] = tris[3 * o + 2];
    w++;
  }
  if (geo.index.addUpdateRange) {
    geo.index.clearUpdateRanges();
    // 앞쪽(가구 아닌 삼각형)이 이미 GPU 에 올라가 있으면 바뀐 뒤쪽만 보낸다. 아직이면 범위를 두지 않아 전체가 올라간다
    if (m.synced) geo.index.addUpdateRange(m.unowned * 3, own.length * 3);
  }
  geo.index.needsUpdate = true;
  geo.setDrawRange(0, w * 3);
  m.hidden = own.length - (w - m.unowned);
}

// 스캔에서 숨길 가구.
//   점구름: 뺀 가구 + 가구 GLB 가 따로 떠 있는 가구 (점구름은 가구를 모두 담고 있어 GLB 와 두 겹이 된다)
//   방 메시: 뺀 가구 중 가구 GLB 가 없는 것만. 가구 GLB 가 있는 가구는 room.glb 에서 이미 잘려 있다(백엔드 11.19) → 그 자리 벽 · 바닥을 건드리지 않는다
//   단, 장면 파일에서 이미 빠져 있는 가구(서버가 만든 입주 예상 PLY)는 다시 가리지 않는다
function scanHiddenIds(removed) {
  const s = new Set(removed);
  const points = !!scan?.root?.isPoints;
  // 새 방 메시(AI 팀 12.03): 가구 GLB 가 따로 오는 방은 움직이는 가구가 메시에 없고 가구 뒤 벽과 바닥도 채워져 있다.
  // 그래서 방 메시는 아무것도 가리지 않는다 (가리면 채운 벽과 바닥에 구멍이 난다). 빈자리 덮개도 그리지 않는다
  if (!points && [...sceneObjects.values()].some((o) => o.modelUri || o.modelUrl)) return new Set();
  for (const id of objectModels.keys()) { if (points) s.add(id); else s.delete(id); }
  for (const id of sceneRemoved) s.delete(id);
  return s;
}

function applyScanMask(hiddenIds) {
  const root = scan?.root, ids = root?.userData.maskIds;
  if (!ids) return;
  const flags = ids.map((id) => (hiddenIds.has(id) ? 1 : 0)), key = flags.join('');
  if (root.userData.hiddenKey === key) return;
  root.userData.hiddenKey = key;
  const hide = Uint8Array.from(flags);
  if (root.isPoints) applyPointsMask(root, hide);
  else root.traverse((c) => { if (c.isMesh) applyMeshMask(c, hide); });
}

// 방과 따로 온 가구 GLB (objects[].modelUri). 백엔드 규칙(11.19): 원점 = 가구 바운딩 박스 중심인 로컬 좌표, position = 방 안의 중심,
// rotation.yaw = Y축 회전(도), 미터 → 기본값 'center'. GLB 가 원점에 놓여 있지 않으면(방 좌표로 저장된 경우 등) 범위를 보고 다시 고른다.
// objectFrame = GLB 가 어떤 좌표로 저장됐나:
//   'center' 원점 = 상자 중심, 축은 상자에 맞춤(yaw 0) · 'auto' GLB 범위를 보고 아래 중에서 고른다 · 'floor' 원점 = 상자 바닥 중심
//   · 'world' 이미 방(ARKit) 좌표 · 'center-raw' · 'floor-raw' 원점은 그렇지만 이미 yaw 만큼 돌아가 있음 · 'fit' 치수에 맞춰 늘리고 바닥 중심에
// 가구 하나를 못 읽어도 방은 연다. 늦게 끝난 호출이면 false
async function loadObjectModels(objects, removed, sceneFrame, stale) {
  const wanted = new Map(objects.filter((o) => o.modelUrl).map((o) => [o.objectId, o]));
  for (const [id, m] of [...objectModels]) {              // 이번 장면에 없는 가구 · 주소가 바뀐 가구는 지운다
    if (wanted.get(id)?.modelUrl === m.url) continue;
    scanGroup.remove(m.group);
    disposeTree(m.group);
    objectModels.delete(id);
  }
  for (const [id, o] of wanted) {
    let m = objectModels.get(id);
    if (!m) {
      try {
        const gltf = await (await gltfLoaderWithDecoders()).loadAsync(o.modelUrl);
        if (stale()) { disposeTree(gltf.scene); return false; }
        const b = new THREE.Box3().setFromObject(gltf.scene);       // GLB 자기 좌표에서의 범위 (좌표 기준 판단용)
        const group = new THREE.Group();
        group.add(prepareScan(gltf.scene));
        scanGroup.add(group);
        m = { url: o.modelUrl, group, box: b.isEmpty() ? null : { center: b.getCenter(new THREE.Vector3()), size: b.getSize(new THREE.Vector3()) } };
        objectModels.set(id, m);
      } catch (e) {
        console.warn('가구 모델을 읽지 못했습니다', id, e?.message || e);
        continue;
      }
    }
    placeObjectModel(m, o, o.modelFrame || sceneFrame || 'center');
    m.group.visible = !removed.has(id);
    objectMeshes.set(id, m.group);
  }
  return !stale();
}

function placeObjectModel(m, o, frame) {
  const group = m.group, model = group.children[0], dm = o.dimensions;
  model.position.set(0, 0, 0);
  model.scale.set(1, 1, 1);
  group.rotation.set(0, 0, 0);
  if (frame === 'auto') frame = m.box ? detectFrame(m.box, o) : 'center';
  else if (frame === 'center' && m.box && offCenter(m.box, o)) {
    frame = detectFrame(m.box, o);                     // 규칙과 달리 원점에서 멀리 있는 GLB → 범위로 자리를 다시 고른다
    console.warn('가구 GLB 가 원점(상자 중심)에 있지 않아 범위로 자리를 고름', o.objectId, frame);
  }
  m.frame = frame;
  if (frame === 'world') { group.position.set(0, 0, 0); return; }
  const raw = frame.endsWith('-raw'), base = raw ? frame.slice(0, -4) : frame;
  if (base === 'fit') fitToDims(model, dm);
  const y = base === 'floor' || base === 'fit' ? o.position.y - dm.height / 2 : o.position.y;
  group.position.set(o.position.x, y, o.position.z);
  group.rotation.y = raw ? 0 : (o.rotation?.yaw ?? 0) * D2R;
}

// GLB 범위의 가운데가 원점에서 상자 크기의 1/4 이상(+5 cm) 떨어져 있으면 '상자 중심 원점'이 아니다
function offCenter(box, o) {
  const d = o.dimensions, c = box.center;
  return Math.hypot(c.x, c.y, c.z) > 0.25 * Math.hypot(d.width, d.height, d.depth) + 0.05;
}

// GLB 범위(가운데 · 크기)가 어느 저장 방식과 가장 잘 맞는가. 같으면 앞의 것(상자 중심)을 고른다.
// 크기가 어느 것과도 크게 다르면(단위가 다르거나 크기를 맞추지 않은 모델) 치수에 맞춰 늘린다(fit)
function detectFrame(box, o) {
  const d = o.dimensions, th = (o.rotation?.yaw ?? 0) * D2R, c = Math.abs(Math.cos(th)), s = Math.abs(Math.sin(th));
  const canon = [d.width, d.height, d.depth];
  const turned = [d.width * c + d.depth * s, d.height, d.width * s + d.depth * c];      // yaw 만큼 돈 상자의 축 정렬 범위
  const P = o.position, diag = Math.hypot(d.width, d.height, d.depth) || 1, sum = d.width + d.height + d.depth || 1;
  const cands = [
    ['center', [0, 0, 0], canon], ['floor', [0, d.height / 2, 0], canon], ['world', [P.x, P.y, P.z], turned],
    ['center-raw', [0, 0, 0], turned], ['floor-raw', [0, d.height / 2, 0], turned],
  ];
  const bc = box.center, bs = box.size;
  let best = null;
  for (const [name, ec, es] of cands) {
    const pe = Math.hypot(bc.x - ec[0], bc.y - ec[1], bc.z - ec[2]) / diag;
    const se = (Math.abs(bs.x - es[0]) + Math.abs(bs.y - es[1]) + Math.abs(bs.z - es[2])) / sum;
    if (!best || pe + se < best.score - 1e-6) best = { name, score: pe + se, se };
  }
  return best.se > 0.5 ? 'fit' : best.name;
}

// 서버가 방 구조(roomGeometry)를 안 줬으면 방 메시의 크기에서 바닥 · 천장 · 범위를 잡고 앱에 알린다 (tok: 이 장면의 표)
function adoptScanBounds(tok = {}) {
  const target = scan?.root || (splat ?? null);
  if (!target) return;
  const b = new THREE.Box3().setFromObject(target);
  if (b.isEmpty() || !Number.isFinite(b.min.x)) return;
  const v = (p) => ({ x: p.x, y: p.y, z: p.z });
  const dy = b.min.y - (room ? room.floorY : 0);
  room = { ...room, floorY: b.min.y, ceilingY: b.max.y, bboxMin: v(b.min), bboxMax: v(b.max), adopted: true };
  // 이미 놓은 가구는 새 바닥으로 함께 옮긴다: 바닥에서 띄운 높이(앱의 elevation)는 그대로
  if (dy) for (const f of furn.values()) { f.root.position.y += dy; placeFloorMarks(f); }
  post({ type: 'bounds', min: room.bboxMin, max: room.bboxMax, ...tok });
}

// ---------------------------------------------------------------- glass (서버가 LiDAR 로 찾은 투명 유리)
// LiDAR 레이저는 맑은 유리를 통과해서 스캔(3DGS · 점 · 메시)에는 유리 자리가 비어 있다. 서버(tools/capture/glass_tools.py)가
// 그 자리를 찾아 SpaceResponse.glass 로 보내 준다: position = 중심, rotation.yaw, dimensions(width · height · depth).
const GLASS_KO = { window: '유리창', door: '유리문', wall: '유리벽', gap: '유리벽' };

// RoomPlan 창 · 문과 같은 자리에 서버가 찾은 유리가 있는가 (있으면 RoomPlan 상자 대신 실제 크기의 유리를 그린다)
function nearGlass(o, glassList) {
  return glassList.some((g) =>
    Math.hypot(g.position.x - o.position.x, g.position.z - o.position.z) < Math.max(0.5, o.dimensions.width / 2) &&
    Math.abs(g.position.y - o.position.y) < Math.max(0.5, o.dimensions.height / 2));
}

function buildGlass(glassList) {
  for (const g of glassList) {
    const dm = g.dimensions;
    const geo = new THREE.BoxGeometry(Math.max(dm.width, 0.01), Math.max(dm.height, 0.01), Math.max(dm.depth || 0.01, 0.01));
    const pane = new THREE.Mesh(geo, new THREE.MeshStandardMaterial({
      color: 0xcfe7ff, emissive: 0x86b9e6, emissiveIntensity: 0.3, roughness: 0.1, metalness: 0,
      transparent: true, opacity: 0.35, depthWrite: false, side: THREE.DoubleSide,
    }));
    pane.renderOrder = 5;                       // 스캔 · 벽 다음에 겹쳐 그린다 (뒤가 비쳐 보이게)
    const rim = new THREE.LineSegments(new THREE.EdgesGeometry(geo),
      new THREE.LineBasicMaterial({ color: 0xe6f4ff, transparent: true, opacity: 0.85 }));
    const grp = new THREE.Group();
    grp.add(pane, rim);
    grp.position.set(g.position.x, g.position.y, g.position.z);
    grp.rotation.y = (g.rotation?.yaw ?? 0) * D2R;
    world.add(grp);
  }
}

// ---------------------------------------------------------------- 거울 (AI 팀 12.03, mirror.json)
// mirror.json 의 사각형(center, normal, u, v, width, height)에 평면 반사를 그린다.
// 반사 카메라로 장면을 한 번 더 그려 텍스처로 붙이는 three.js Reflector 를 쓴다 (웹 web/shell.html 과 같은 방식).
// 폰 부담을 줄이려고 텍스처는 1 m 에 300 px 쯤(화면 밀도 반영)으로 잡고 1024 px 을 넘지 않는다. 화면 밖이거나 뒤에서 보면 Reflector 가 그리지 않는다
const vec3 = (a) => (Array.isArray(a) ? new THREE.Vector3(+a[0] || 0, +a[1] || 0, +a[2] || 0)
                                      : new THREE.Vector3(+a?.x || 0, +a?.y || 0, +a?.z || 0));
async function buildMirrors(list) {
  disposeMirrors();
  if (!list.length) return;
  let Reflector;
  try { ({ Reflector } = await import('three/addons/objects/Reflector.js')); }
  catch (e) { console.warn('거울 모듈을 불러오지 못했습니다', e?.message || e); return; }
  const pr = renderer.getPixelRatio(), px = (len) => Math.min(1024, Math.max(128, Math.round(len * 300 * pr)));
  for (const m of list) {
    const w = Number(m.width), h = Number(m.height);
    if (!(w > 0.05 && h > 0.05)) continue;
    const c = vec3(m.center), n = vec3(m.normal);
    if (n.lengthSq() < 1e-8) continue;
    n.normalize();
    if (room?.bboxMin && roomCenter().setY(c.y).sub(c).dot(n) < 0) n.negate();   // 법선이 방 안쪽을 보게 (뒤에서 보면 반사가 안 그려진다)
    const u = vec3(m.u);
    u.addScaledVector(n, -u.dot(n));                        // 거울 면 위로
    if (u.lengthSq() < 1e-8) u.copy(Math.abs(n.y) < 0.9 ? new THREE.Vector3(0, 1, 0).cross(n) : new THREE.Vector3(1, 0, 0).cross(n));
    u.normalize();
    const v = new THREE.Vector3().crossVectors(n, u);       // 오른손 좌표: u × v = n
    const mirror = new Reflector(new THREE.PlaneGeometry(w, h), { textureWidth: px(w), textureHeight: px(h), color: 0xd9dcde, clipBias: 0.003 });
    mirror.quaternion.setFromRotationMatrix(new THREE.Matrix4().makeBasis(u, v, n));
    mirror.position.copy(c).addScaledVector(n, 0.004);      // 벽과 겹쳐 깜빡이지 않게 4 mm 앞으로
    mirror.userData.mirror = true;
    world.add(mirror);
    mirrors.push(mirror);
  }
}
function disposeMirrors() {
  for (const m of mirrors) { m.parent?.remove(m); m.dispose?.(); m.geometry?.dispose(); }
  mirrors = [];
}

function buildOverlay(objects, removed, glassList = []) {
  const r = room, h = r.ceilingY - r.floorY;
  for (const w of r.walls || []) {
    const a = new THREE.Vector3(w.from[0], r.floorY, w.from[1]);
    const b = new THREE.Vector3(w.to[0], r.floorY, w.to[1]);
    const up = new THREE.Vector3(0, w.height ?? h, 0);
    overlay.add(seg(a, b, 0xffffff, 0.9), seg(a.clone().add(up), b.clone().add(up), 0xffffff, 0.35));
    const l = label(`${a.distanceTo(b).toFixed(2)} m`);
    l.position.copy(a).lerp(b, 0.5).setY(r.floorY + 0.05);
    overlay.add(l);
  }
  const addOpening = (o, color, text, cls) => {
    const lines = box(o.dimensions, color);
    lines.position.set(o.position.x, o.position.y, o.position.z);
    lines.rotation.y = (o.rotation?.yaw ?? 0) * D2R;
    const l = label(`${text} ${o.dimensions.width.toFixed(2)} m`, cls);
    l.position.set(o.position.x, o.position.y + o.dimensions.height / 2 + 0.05, o.position.z);
    overlay.add(lines, l);
  };
  for (const o of r.doors || []) if (!nearGlass(o, glassList)) addOpening(o, 0xff9933, '문', 'door');
  for (const o of r.windows || []) if (!nearGlass(o, glassList)) addOpening(o, 0x66ccff, '창문', 'window');
  for (const g of glassList) addOpening(g, 0x9fe3ff, GLASS_KO[g.glassKind] ?? '유리', 'window');

  // 층고는 화면 위 알약(가로 × 세로 · 층고 · 넓이)에 이미 있어 3D 안에는 적지 않는다 — 천장 라벨이 그 알약과 겹쳐 보였다 (11.22)
  const names = objectNames(objects);
  for (const o of objects) {
    const lines = box(o.dimensions, ownColor(o.ownershipType));
    lines.position.set(o.position.x, o.position.y, o.position.z);
    lines.rotation.y = (o.rotation?.yaw ?? 0) * D2R;
    const lb = label(`${names.get(o.objectId)}\n${fmtDims(o.dimensions)}`, 'obj');
    lb.position.set(o.position.x, o.position.y + o.dimensions.height / 2 + 0.08, o.position.z);
    overlay.add(lines, lb);
    objectViz.set(o.objectId, { lines, label: lb });
    if (removed.has(o.objectId)) { lines.visible = false; lb.visible = false; }
  }
}

// ---------------------------------------------------------------- blockout (단순 3D 모형)
// 스캔(3DGS·포인트) 없이 roomGeometry(벽·문·창) + objects(가구 상자)만으로 방을 그린다.
const KO = {
  bed: '침대', table: '책상', desk: '책상', chair: '의자', sofa: '소파', storage: '수납장', closet: '옷장', wardrobe: '옷장',
  refrigerator: '냉장고', washerDryer: '세탁기', sink: '싱크대', stove: '가스레인지', oven: '오븐', dishwasher: '식기세척기',
  toilet: '변기', bathtub: '욕조', television: 'TV', fireplace: '벽난로', stairs: '계단', other: '가구',
};
const koName = (c) => KO[c] ?? c ?? '가구';
const objName = (o) => (o.labelKo && String(o.labelKo).trim()) || koName(o.category);

// 같은 이름이 둘 이상이면 받은 순서대로 번호를 붙인다 ("수납장 1", "수납장 2").
// 앱(Fmt.objectNames)도 같은 목록 · 같은 순서로 같은 번호를 붙여서, 가구 구분 · 가구 빼기 목록과 3D 라벨이 맞는다
function objectNames(objects) {
  const count = new Map(), seen = new Map(), out = new Map();
  for (const o of objects) { const n = objName(o); count.set(n, (count.get(n) || 0) + 1); }
  for (const o of objects) {
    const n = objName(o);
    if (count.get(n) < 2) { out.set(o.objectId, n); continue; }
    const k = (seen.get(n) || 0) + 1;
    seen.set(n, k);
    out.set(o.objectId, `${n} ${k}`);
  }
  return out;
}

function stdMat(color, extra = {}) {
  return new THREE.MeshStandardMaterial({ color, roughness: 0.85, metalness: 0, ...extra });
}

// 바닥 나무결 (캔버스로 그린 반복 텍스처)
function woodTexture() {
  const c = document.createElement('canvas');
  c.width = 256; c.height = 256;
  const g = c.getContext('2d');
  const tones = ['#d9c09d', '#d0b48e', '#ddc6a6', '#cdb08a'];
  for (let i = 0; i < 4; i++) {
    const x0 = i * 64;
    g.fillStyle = tones[i];
    g.fillRect(x0, 0, 64, 256);
    g.fillStyle = 'rgba(120,85,50,0.10)';
    for (let k = 0; k < 16; k++) g.fillRect(x0 + ((k * 37 + i * 11) % 64), 0, 1, 256);   // 나뭇결
    g.fillStyle = 'rgba(90,60,35,0.35)';
    g.fillRect(x0, 0, 1.5, 256);                                                     // 판자 이음새
    g.fillRect(x0, (i * 97) % 256, 64, 1.5);
  }
  const t = new THREE.CanvasTexture(c);
  t.wrapS = t.wrapT = THREE.RepeatWrapping;
  t.colorSpace = THREE.SRGBColorSpace;
  t.anisotropy = 4;
  return t;
}

function buildBlockout(objects, removed, glassList = []) {
  const r = room, h = r.ceilingY - r.floorY;
  const w = r.bboxMax.x - r.bboxMin.x, d = r.bboxMax.z - r.bboxMin.z;
  const c = roomCenter();

  const tex = woodTexture();
  tex.repeat.set(w / 0.72, d / 1.2);
  const floor = new THREE.Mesh(new THREE.PlaneGeometry(w, d), stdMat(0xffffff, { map: tex, roughness: 0.75 }));
  floor.rotation.x = -Math.PI / 2;
  floor.position.set(c.x, r.floorY, c.z);
  world.add(floor);

  const ceiling = new THREE.Mesh(new THREE.PlaneGeometry(w, d), stdMat(0xfbfbfa));
  ceiling.rotation.x = Math.PI / 2;            // 아래를 향한 면만 보인다 (위에서 볼 때는 안 보임)
  ceiling.position.set(c.x, r.ceilingY, c.z);
  world.add(ceiling);

  const wallMat = stdMat(0xf1eee8, { roughness: 0.95 });
  const T = 0.1;
  for (const wl of r.walls || []) {
    const ax = wl.from[0], az = wl.from[1], bx = wl.to[0], bz = wl.to[1];
    const len = Math.hypot(bx - ax, bz - az);
    if (len < 1e-3) continue;
    const dx = (bx - ax) / len, dz = (bz - az) / len;
    const mx = (ax + bx) / 2, mz = (az + bz) / 2;
    let nx = -dz, nz = dx;                                   // from→to 는 실내면 → 두께는 바깥쪽으로
    if (nx * (mx - c.x) + nz * (mz - c.z) < 0) { nx = -nx; nz = -nz; }
    const wh = wl.height ?? h;
    const m = new THREE.Mesh(new THREE.BoxGeometry(len + T, wh, T), wallMat);
    m.position.set(mx + nx * T / 2, r.floorY + wh / 2, mz + nz * T / 2);
    m.rotation.y = Math.atan2(-dz, dx);                      // 로컬 x 축을 벽 방향으로 (yaw 규약과 동일)
    world.add(m);
    // 걸레받이
    const base = new THREE.Mesh(new THREE.BoxGeometry(len, 0.07, 0.012), stdMat(0xe2ddd4));
    base.position.set(mx - nx * 0.006, r.floorY + 0.035, mz - nz * 0.006);
    base.rotation.y = m.rotation.y;
    world.add(base);
  }

  const opening = (o, mat, extraDepth) => {
    const dm = o.dimensions;
    const m = new THREE.Mesh(new THREE.BoxGeometry(dm.width, dm.height, Math.max(dm.depth ?? 0.1, 0.1) + extraDepth), mat);
    m.position.set(o.position.x, o.position.y, o.position.z);
    m.rotation.y = (o.rotation?.yaw ?? 0) * D2R;
    world.add(m);
    return m;
  };
  const doorMat = stdMat(0xc49b72, { roughness: 0.7 });
  for (const o of r.doors || []) {
    if (nearGlass(o, glassList)) continue;      // 서버가 유리문으로 찾은 문은 buildGlass 가 유리로 그린다
    const door = opening(o, doorMat, 0.04);
    const knob = new THREE.Mesh(new THREE.SphereGeometry(0.03, 12, 8), stdMat(0xd8d8dc, { metalness: 0.6, roughness: 0.3 }));
    knob.position.set(o.dimensions.width / 2 - 0.1, 0.0, 0);
    knob.scale.set(1, 1, 3.2);
    door.add(knob);
  }
  const glass = stdMat(0xcfe7ff, { emissive: 0x86b9e6, emissiveIntensity: 0.55, roughness: 0.15, transparent: true, opacity: 0.9 });
  for (const o of r.windows || []) {
    if (nearGlass(o, glassList)) continue;      // 서버가 찾은 유리(실제 유리 크기)가 있으면 buildGlass 가 그린다
    opening(o, glass, 0.03);
    const frame = new THREE.LineSegments(
      new THREE.EdgesGeometry(new THREE.BoxGeometry(o.dimensions.width, o.dimensions.height, 0.16)),
      new THREE.LineBasicMaterial({ color: 0xffffff }));
    frame.position.set(o.position.x, o.position.y, o.position.z);
    frame.rotation.y = (o.rotation?.yaw ?? 0) * D2R;
    world.add(frame);
  }

  for (const o of objects) {
    if (o.modelUrl) continue;                   // 가구 GLB 가 따로 오면 loadObjectModels 가 그린다
    const g = furnitureModel(o.category, o.dimensions, false);
    g.position.set(o.position.x, o.position.y - o.dimensions.height / 2, o.position.z);   // 상자 중심 → 바닥 중심
    g.rotation.y = (o.rotation?.yaw ?? 0) * D2R;
    g.visible = !removed.has(o.objectId);
    world.add(g);
    objectMeshes.set(o.objectId, g);
  }
}

// 가구 종류 → 단순 모형. 원점 = 바닥 중심, 가로(width)=x, 깊이(depth)=z, 등받이·머리판은 -z 쪽.
function normKind(k) {
  k = String(k || '').toLowerCase();
  if (k.includes('bed')) return 'bed';
  if (k.includes('sofa') || k.includes('couch')) return 'sofa';
  if (k === 'table' || k.includes('desk')) return 'table';
  if (k.includes('chair')) return 'chair';
  if (k.includes('storage') || k.includes('closet') || k.includes('wardrobe') || k.includes('cabinet') || k.includes('shelf')) return 'storage';
  if (k.includes('refrigerator') || k.includes('fridge')) return 'fridge';
  if (k.includes('dishwasher') || k.includes('sink') || k.includes('stove') || k.includes('oven')) return 'counter';
  if (k.includes('washer') || k.includes('dryer')) return 'washer';
  if (k.includes('toilet')) return 'toilet';
  if (k.includes('bathtub')) return 'bathtub';
  if (k.includes('television') || k === 'tv') return 'tv';
  return 'box';
}

function furnitureModel(kind, dm, mine) {
  const g = new THREE.Group();
  const W = Math.max(dm.width, 0.05), H = Math.max(dm.height, 0.05), D = Math.max(dm.depth, 0.05);
  const C = mine
    ? { wood: 0xa8c89d, woodDark: 0x82a978, fabric: 0x96c08a, fabricDark: 0x7fae73, sheet: 0xf4f9f1, blanket: 0x6a9a5e, light: 0xe1eed9, dark: 0x4c7343, metal: 0xd3e4cc }
    : { wood: 0xc8a27c, woodDark: 0x9c7552, fabric: 0x97a3ae, fabricDark: 0x86919c, sheet: 0xf6f5f1, blanket: 0x7f9cc4, light: 0xebe7df, dark: 0x3d4046, metal: 0xd7dade };
  const part = (w, h, d, x, y, z, color, extra) => {   // (x, y, z) = 바닥 중심
    const m = new THREE.Mesh(new THREE.BoxGeometry(Math.max(w, 0.01), Math.max(h, 0.01), Math.max(d, 0.01)), stdMat(color, extra));
    m.position.set(x, y + Math.max(h, 0.01) / 2, z);
    g.add(m);
    return m;
  };
  switch (normKind(kind)) {
    case 'bed': {
      const top = Math.min(0.55, H), frameH = Math.min(0.3, top * 0.55);
      part(W, frameH, D, 0, 0, 0, C.wood);
      part(W - 0.04, top - frameH, D - 0.1, 0, frameH, 0.03, C.sheet);
      part(W + 0.01, 0.06, D * 0.58, 0, top - 0.035, D / 2 - D * 0.29, C.blanket);
      const pillows = W > 1.25 ? 2 : 1, pw = (W - 0.2) / pillows - 0.05;
      for (let i = 0; i < pillows; i++) part(pw, 0.1, 0.34, -W / 2 + 0.1 + pw / 2 + i * (pw + 0.1), top, -D / 2 + 0.3, 0xffffff);
      if (H > top + 0.12) part(W, H, 0.06, 0, 0, -D / 2 + 0.03, C.woodDark);
      break;
    }
    case 'sofa': {
      const seat = Math.min(0.42, H * 0.55), arm = Math.min(0.18, W * 0.12), back = Math.min(0.22, D * 0.3);
      part(W, seat, D, 0, 0, 0, C.fabric);
      part(W, H - seat, back, 0, seat, -D / 2 + back / 2, C.fabricDark);
      const armH = Math.min(H, seat + 0.2);
      part(arm, armH, D, -W / 2 + arm / 2, 0, 0, C.fabricDark);
      part(arm, armH, D, W / 2 - arm / 2, 0, 0, C.fabricDark);
      part(Math.min(0.4, W * 0.25), 0.3, 0.12, -W / 4, seat, -D / 2 + back + 0.07, 0xe8c996);
      break;
    }
    case 'table': {
      const t = 0.035, leg = 0.045;
      part(W, t, D, 0, H - t, 0, C.wood);
      for (const sx of [-1, 1]) for (const sz of [-1, 1]) {
        part(leg, H - t, leg, sx * (W / 2 - 0.04), 0, sz * (D / 2 - 0.04), C.dark);
      }
      break;
    }
    case 'chair': {
      const seatY = Math.min(0.46, H * 0.5), leg = 0.03;
      part(W, 0.05, D, 0, seatY - 0.05, 0, C.dark);
      for (const sx of [-1, 1]) for (const sz of [-1, 1]) {
        part(leg, seatY - 0.05, leg, sx * (W / 2 - 0.04), 0, sz * (D / 2 - 0.04), C.dark);
      }
      part(W, H - seatY, 0.05, 0, seatY, -D / 2 + 0.025, C.dark);
      break;
    }
    case 'storage': {
      part(W, H, D, 0, 0, 0, C.light);
      const front = D / 2 + 0.004;
      if (H < 0.75) {
        part(W - 0.04, 0.008, 0.006, 0, H * 0.5, front, 0xb9b3a8);
        part(0.12, 0.02, 0.02, 0, H * 0.72, front + 0.01, 0xa8a8ae);
      } else {
        if (W > 0.55) part(0.008, H - 0.06, 0.006, 0, 0.03, front, 0xb9b3a8);
        const hx = W > 0.55 ? 0.05 : W / 2 - 0.08;
        part(0.02, 0.2, 0.02, -hx, H * 0.48, front + 0.01, 0xa8a8ae);
        if (W > 0.55) part(0.02, 0.2, 0.02, hx, H * 0.48, front + 0.01, 0xa8a8ae);
      }
      break;
    }
    case 'fridge': {
      part(W, H, D, 0, 0, 0, C.metal);
      part(W, 0.012, 0.006, 0, H * 0.62, D / 2 + 0.004, 0x9ea3a8);
      part(0.025, 0.32, 0.03, W / 2 - 0.07, H * 0.68, D / 2 + 0.016, 0x9ea3a8);
      part(0.025, 0.28, 0.03, W / 2 - 0.07, H * 0.25, D / 2 + 0.016, 0x9ea3a8);
      break;
    }
    case 'washer': {
      part(W, H, D, 0, 0, 0, 0xf3f4f5);
      const r0 = Math.min(W, H) * 0.3;
      const door = new THREE.Mesh(new THREE.CylinderGeometry(r0, r0, 0.03, 32), stdMat(0x4b5763, { roughness: 0.3 }));
      door.rotation.x = Math.PI / 2;
      door.position.set(0, H * 0.45, D / 2 + 0.015);
      g.add(door);
      part(W - 0.06, 0.08, 0.01, 0, H - 0.12, D / 2 + 0.005, 0xc9ced3);
      break;
    }
    case 'counter': {
      part(W, H - 0.04, D, 0, 0, 0, 0xf1f0ec);
      part(W + 0.02, 0.04, D + 0.02, 0, H - 0.04, 0, 0xcbc4ba);
      part(Math.min(0.5, W * 0.4), 0.012, D * 0.5, -W * 0.18, H, 0, 0x9aa3ab);
      const n = Math.max(1, Math.round(W / 0.5));
      for (let i = 1; i < n; i++) part(0.006, H - 0.12, 0.006, -W / 2 + (W / n) * i, 0.06, D / 2 + 0.004, 0xc3bdb2);
      break;
    }
    case 'toilet': {
      part(W * 0.8, H * 0.5, D * 0.75, 0, 0, D * 0.1, 0xfafafa);
      part(W, H, D * 0.25, 0, 0, -D / 2 + D * 0.125, 0xf2f2f2);
      break;
    }
    case 'bathtub': {
      part(W, H, D, 0, 0, 0, 0xf6f7f8);
      part(W - 0.12, 0.01, D - 0.12, 0, H, 0, 0xcfe3ef);
      break;
    }
    case 'tv': {
      part(W, H, Math.min(D, 0.06), 0, 0, 0, 0x202226);
      break;
    }
    default:
      part(W, H, D, 0, 0, 0, mine ? 0xb2d0a8 : 0xd4d0c8);
  }
  return g;
}

// ---------------------------------------------------------------- camera modes
// 1인칭(walk) · 평면(overview = 궤도, OrbitControls). 1인칭은 앱 제안 "1인칭 자유 이동 모드"(11.20)를 따른다:
//  · 바닥과 나란히만 움직이고 벽에서 0.25 m 안으로는 들어가지 않는다(벽을 따라 미끄러짐). 가구는 막지 않는다(가구 사이로 지나다님)
//  · 눈높이 = 발밑 바닥 + eye (앱 오른쪽 바, 0.3 m ~ 천장 − 0.15 m, 기본 1.5 m). 25 cm 이하 단차 · 문턱은 따라간다
//  · 좌우 360°, 위아래 ±80°, 화면 기울기 0(비틀기 무시), 화각 30~90°(핀치)
const walk = { yaw: 0, pitch: -0.15, pos: new THREE.Vector3(0, EYE, 3) };
const FOV_WALK = 72, FOV_OVERVIEW = 65, FOV_MIN = 30, FOV_MAX = 90, PITCH_MAX = 80 * D2R;
const WALK = {
  cell: 0.05,              // 바닥 · 벽 격자 칸 (m)
  wallGap: 0.25,           // 벽에서 이만큼은 떨어져 있는다
  step: 0.25,              // 이 높이까지의 단차 · 문턱은 따라 올라간다
  knee: 0.4, chest: 1.0,   // 이 높이를 지나는 세운 면을 벽으로 본다 (무릎 · 가슴 높이에서 쏜 광선에 해당)
  speed: 1.4,              // 탭 이동 걷는 속도 (m/s)
  stickSpeed: 1.2,         // 조이스틱 끝까지 밀었을 때 (m/s)
  stickRadius: 50,         // 조이스틱 최고 속도 반경 (px)
  tapMove: 8, tapMs: 350,  // 탭: 8 px 이내 · 350 ms 이내
  twoDecide: 12,           // 두 손가락: 이만큼(px) 움직일 때까지 드래그 · 핀치 판정을 보류
};
const fp = {
  eye: EYE, eyeTarget: EYE,   // 눈높이 (발밑 바닥 위, m). 앱 슬라이더 → setEyeHeight (0.1초쯤에 걸쳐 따라감)
  foot: null,                 // 지금 발밑 바닥 높이 (부드럽게 따라감)
  scheme: 'A',                // A = 드래그 둘러보기 · 두 손가락 걷기, B = 왼쪽 조이스틱 · 오른쪽 둘러보기
  passedTwoM: false,          // 눈높이 2 m 를 처음 넘을 때 시선을 15° 내린다 (방이 바로 보이게)
  target: null,               // 탭 이동 목표 { x, z, stuck }
  ring: null,                 // 목표 바닥 표시 (원)
  stick: null,                // 조이스틱 { id, cx, cy, x, y }
  movingUntil: 0,             // 이 시각까지는 움직이는 중으로 본다 (그동안 픽셀 비율을 낮춘다)
  lastT: 0,
};

// ---- 바닥 · 벽 격자 (5 cm). 광선을 매 프레임 수백만 삼각형에 쏘는 대신, 방을 열 때 한 번 훑어 둔다:
//   바닥: 위를 향한 면(법선 y > 0.8)으로 칸마다 바닥 높이 (25 cm 까지의 단차 · 문턱 포함). 없으면 room.floorY.
//   벽: RoomPlan 벽선과 방 메시에서 무릎(0.4 m)이나 가슴(1.0 m) 높이를 지나는 세운 면 둘 다 (12.03). 벽선이 방을 두르면 그 바깥도 벽.
//       벽선만 쓰면 메시 벽이 벽선보다 안쪽에 있는 곳에서 카메라가 벽 속이나 벽 밖에 설 수 있었다.
//   가구 상자 안의 면은 벽 · 바닥으로 치지 않는다(가구 사이로 지나다닐 수 있게). 그 뒤 벽까지 거리 지도를 만든다.
let walkGrid = null;
let scanBoxes = null;           // 방 메시에서 찾은 가구 윗면 (가구 목록이 없는 장면만, findScanTops). 그 밖의 장면은 null

function buildWalkGrid(objects) {
  walkGrid = null;
  scanBoxes = null;
  if (!room) return;
  const t0 = performance.now();
  const pad = 0.6;
  const x0 = room.bboxMin.x - pad, z0 = room.bboxMin.z - pad;
  const w = room.bboxMax.x - room.bboxMin.x + 2 * pad, d = room.bboxMax.z - room.bboxMin.z + 2 * pad;
  const C = Math.max(WALK.cell, Math.max(w, d) / 600);           // 아주 큰 방이면 칸을 키운다 (격자 600 × 600 이하)
  const nx = Math.max(2, Math.ceil(w / C)), nz = Math.max(2, Math.ceil(d / C));
  const floor = new Float32Array(nx * nz).fill(NaN), wall = new Uint8Array(nx * nz);
  const cell = (x, z) => {
    const i = Math.floor((x - x0) / C), j = Math.floor((z - z0) / C);
    return i < 0 || j < 0 || i >= nx || j >= nz ? -1 : j * nx + i;
  };
  const markLine = (ax, az, bx, bz, arr = wall) => {             // 선분이 지나는 칸을 벽으로 (arr: 다른 칸 표에 적을 때)
    const n = Math.max(1, Math.ceil(Math.hypot(bx - ax, bz - az) / (C * 0.5)));
    for (let s = 0; s <= n; s++) {
      const k = cell(ax + (bx - ax) * s / n, az + (bz - az) * s / n);
      if (k >= 0) arr[k] = 1;
    }
  };
  for (const wl of room.walls || []) markLine(wl.from[0], wl.from[1], wl.to[0], wl.to[1]);
  const root = scan?.root;
  let tris = 0;
  // 가구 목록이 없는 방 메시: 가구 윗면 찾기(findScanTops)에 쓸 칸 표. 칸마다 위를 향한 면의 가장 높은 곳 · 바닥 가까이까지 내려오는 세운 면
  const tops = !objects.length && root && !root.isPoints ? new Float32Array(nx * nz).fill(NaN) : null;
  const lowSide = tops ? new Uint8Array(nx * nz) : null;
  if (root && !root.isPoints) {
    const tester = boxTester(objects);
    const fy = room.floorY, lo = fy - 0.3, hi = fy + WALK.step + 0.02, knee = fy + WALK.knee, chest = fy + WALK.chest;
    const tLo = fy + SCAN_TOP.min, tHi = Math.min(room.ceilingY - SCAN_TOP.ceil, fy + SCAN_TOP.maxH), sLo = fy + SCAN_TOP.low;
    root.updateWorldMatrix(true, true);
    root.traverse((m) => {
      if (!m.isMesh) return;
      const geo = m.geometry, pos = geo.getAttribute('position');
      if (!pos) return;
      const e = m.matrixWorld.elements;
      const flat = !pos.isInterleavedBufferAttribute && !pos.normalized && pos.itemSize === 3 ? pos.array : null;
      const P = new Float64Array(9);
      const vtx = (vi, o) => {
        const x = flat ? flat[3 * vi] : pos.getX(vi), y = flat ? flat[3 * vi + 1] : pos.getY(vi), z = flat ? flat[3 * vi + 2] : pos.getZ(vi);
        P[o] = e[0] * x + e[4] * y + e[8] * z + e[12];
        P[o + 1] = e[1] * x + e[5] * y + e[9] * z + e[13];
        P[o + 2] = e[2] * x + e[6] * y + e[10] * z + e[14];
      };
      const idx = geo.index?.array, T = idx ? Math.floor(idx.length / 3) : Math.floor(pos.count / 3);
      tris += T;
      for (let t = 0; t < T; t++) {
        vtx(idx ? idx[3 * t] : 3 * t, 0); vtx(idx ? idx[3 * t + 1] : 3 * t + 1, 3); vtx(idx ? idx[3 * t + 2] : 3 * t + 2, 6);
        const ux = P[3] - P[0], uy = P[4] - P[1], uz = P[5] - P[2], vx = P[6] - P[0], vy = P[7] - P[1], vz = P[8] - P[2];
        const lx = uy * vz - uz * vy, ly = uz * vx - ux * vz, lz = ux * vy - uy * vx, l = Math.hypot(lx, ly, lz);
        if (l < 1e-12) continue;
        const ny = ly / l, cx = (P[0] + P[3] + P[6]) / 3, cy = (P[1] + P[4] + P[7]) / 3, cz = (P[2] + P[5] + P[8]) / 3;
        if (ny > 0.8) {                                          // 위를 향한 면 → 바닥 (단차 25 cm 까지)
          if (tops && cy >= tLo && cy <= tHi) rasterFloor(P, cy, tops);   // 가구 윗면 후보
          if (cy < lo || cy > hi) continue;
          if (tester.near(cx, cy, cz) && tester.test(cx, cy, cz, [lx / l, ny, lz / l]) >= 0) continue;
          rasterFloor(P, cy);
        } else if (Math.abs(ny) < 0.35) {                       // 세운 면 → 무릎이나 가슴 높이를 지나면 벽
          const ylo = Math.min(P[1], P[4], P[7]), yhi = Math.max(P[1], P[4], P[7]);
          if (lowSide && ylo <= sLo && yhi >= fy + 0.05) {          // 바닥 가까이까지 내려오는 세운 면 (가구 옆면 · 다리 · 벽)
            markLine(P[0], P[2], P[3], P[5], lowSide); markLine(P[3], P[5], P[6], P[8], lowSide); markLine(P[6], P[8], P[0], P[2], lowSide);
          }
          if (!((ylo <= knee && yhi >= knee) || (ylo <= chest && yhi >= chest))) continue;
          if (tester.near(cx, cy, cz) && tester.test(cx, cy, cz, [lx / l, ny, lz / l]) >= 0) continue;
          markLine(P[0], P[2], P[3], P[5]); markLine(P[3], P[5], P[6], P[8]); markLine(P[6], P[8], P[0], P[2]);
        }
      }
    });
  }
  function rasterFloor(Q, y, arr = floor) {                      // 삼각형이 덮는 칸의 바닥 높이 (여럿이면 높은 쪽 = 문턱)
    const ia = Math.floor((Math.min(Q[0], Q[3], Q[6]) - x0) / C), ib = Math.floor((Math.max(Q[0], Q[3], Q[6]) - x0) / C);
    const ja = Math.floor((Math.min(Q[2], Q[5], Q[8]) - z0) / C), jb = Math.floor((Math.max(Q[2], Q[5], Q[8]) - z0) / C);
    const small = (ib - ia + 1) * (jb - ja + 1) <= 9;
    const d0 = (Q[5] - Q[8]) * (Q[0] - Q[6]) + (Q[6] - Q[3]) * (Q[2] - Q[8]);
    for (let j = Math.max(0, ja); j <= Math.min(nz - 1, jb); j++) {
      for (let i = Math.max(0, ia); i <= Math.min(nx - 1, ib); i++) {
        if (!small && Math.abs(d0) > 1e-12) {                    // 큰 삼각형은 칸 가운데가 삼각형 안일 때만
          const px = x0 + (i + 0.5) * C, pz = z0 + (j + 0.5) * C;
          const a = ((Q[5] - Q[8]) * (px - Q[6]) + (Q[6] - Q[3]) * (pz - Q[8])) / d0;
          const b = ((Q[8] - Q[2]) * (px - Q[6]) + (Q[0] - Q[6]) * (pz - Q[8])) / d0;
          if (a < -0.02 || b < -0.02 || a + b > 1.02) continue;
        }
        const k = j * nx + i;
        if (!(arr[k] >= y)) arr[k] = y;
      }
    }
  }
  // 윤곽 바깥 칸(벽선이 방을 두르지 못하면 방 범위 상자 바깥)과 L자 방의 패인 자리도 벽으로 본다. 벽선 사이 틈으로 방 밖에 나가거나,
  // 방 밖에서 시작하거나, 평면에서 두 번 탭한 방 밖 바닥으로 들어가지 않게 (사용자 12.03)
  for (let j = 0; j < nz; j++) {
    for (let i = 0; i < nx; i++) {
      const px = x0 + (i + 0.5) * C, pz = z0 + (j + 0.5) * C;
      if (insideDist(px, pz) < -0.05 || offRoom(px, pz)) wall[j * nx + i] = 1;
    }
  }
  for (let i = 0; i < nx; i++) { wall[i] = 1; wall[(nz - 1) * nx + i] = 1; }     // 격자 가장자리 = 벽 (방 밖으로 멀리 못 나감)
  for (let j = 0; j < nz; j++) { wall[j * nx] = 1; wall[j * nx + nx - 1] = 1; }
  // 벽까지 거리 (두 번 훑는 근사 거리 변환, 대각선 √2)
  const dist = new Float32Array(nx * nz), D1 = C, D2 = C * Math.SQRT2;
  for (let k = 0; k < dist.length; k++) dist[k] = wall[k] ? 0 : 1e9;
  for (let j = 0; j < nz; j++) {
    for (let i = 0; i < nx; i++) {
      const k = j * nx + i;
      let v = dist[k];
      if (i > 0) v = Math.min(v, dist[k - 1] + D1);
      if (j > 0) {
        v = Math.min(v, dist[k - nx] + D1);
        if (i > 0) v = Math.min(v, dist[k - nx - 1] + D2);
        if (i < nx - 1) v = Math.min(v, dist[k - nx + 1] + D2);
      }
      dist[k] = v;
    }
  }
  for (let j = nz - 1; j >= 0; j--) {
    for (let i = nx - 1; i >= 0; i--) {
      const k = j * nx + i;
      let v = dist[k];
      if (i < nx - 1) v = Math.min(v, dist[k + 1] + D1);
      if (j < nz - 1) {
        v = Math.min(v, dist[k + nx] + D1);
        if (i < nx - 1) v = Math.min(v, dist[k + nx + 1] + D2);
        if (i > 0) v = Math.min(v, dist[k + nx - 1] + D2);
      }
      dist[k] = v;
    }
  }
  if (tops) scanBoxes = findScanTops({ x0, z0, C, nx, nz }, tops, lowSide);
  walkGrid = { x0, z0, C, nx, nz, floor, wall, dist, tris, ms: Math.round(performance.now() - t0) };
}

// ---- 가구 목록이 없는 방 메시의 가구 윗면 (사용자 12.04)
// 서버가 가구 목록(objects)을 주지 않은 방은 침대 · 책상이 방 메시 안에만 있어서, 내 가구를 그 위에 얹거나(얹기 · 중력) 부딪힘을 볼
// 수 없었다 (데모 월세 1000/65: 내 가구가 스캔된 침대를 뚫고 지나갔다). buildWalkGrid 가 위를 향한 면을 바닥 위 12 cm 에서 천장 아래
// 20 cm (바닥 위 2.2 m 까지) 사이에서 칸마다 가장 높은 것으로 모아 두면, 여기서 높이가 6 cm 안으로 이어진 방 안 칸 묶음 중 넓이가
// 0.12 ~ 6 m² 이고, 둘레 10 cm 안에 바닥 가까이(바닥 위 30 cm 아래)까지 내려오는 세운 면이 있는 것을 고른다 (천장 등처럼 공중에 뜬
// 면은 뺀다). 상자는 바닥에서 윗면(칸 높이의 가운데 값)까지. 방향은 벽과 나란히 (벽이 없거나 다른 방향이 훨씬 꼭 맞으면 그 방향).
// 크기는 칸 자리의 2 ~ 98 % 범위 (가장자리의 가는 돌기는 뺀다). 넓은 것부터 12개까지 앱에 알리고(scanSurfaces), 앱이 받침 · 충돌에 쓴다
const SCAN_TOP = { min: 0.12, ceil: 0.2, maxH: 2.2, join: 0.06, minArea: 0.12, maxArea: 6, low: 0.3, ring: 2, trim: 0.02, max: 12 };

// 벽이 주로 향하는 방향 (라디안, +x 에서 +z 쪽으로 잰 각). 90° 마다 같은 방향으로 보고 길이로 가중해 평균한다. 벽이 없으면 null
function wallAngle() {
  let sx = 0, sy = 0;
  for (const w of room.walls || []) {
    const dx = w.to[0] - w.from[0], dz = w.to[1] - w.from[1], l = Math.hypot(dx, dz), t = Math.atan2(dz, dx);
    sx += l * Math.cos(4 * t); sy += l * Math.sin(4 * t);
  }
  return Math.hypot(sx, sy) > 1e-6 ? Math.atan2(sy, sx) / 4 : null;
}

function findScanTops(g, tops, lowSide) {
  const { x0, z0, C, nx, nz } = g, n = nx * nz, fy = room.floorY;
  const ok = new Uint8Array(n);
  for (let k = 0; k < n; k++) {
    if (!(tops[k] >= fy)) continue;                               // 윗면 없음 (NaN)
    const x = x0 + (k % nx + 0.5) * C, z = z0 + (Math.floor(k / nx) + 0.5) * C;
    if (insideDist(x, z) >= 0 && !offRoom(x, z)) ok[k] = 1;      // 방 안만 (벽 너머 · 창밖은 뺀다)
  }
  const comp = new Int32Array(n).fill(-1), phi0 = wallAngle(), found = [];
  for (let k0 = 0; k0 < n; k0++) {
    if (!ok[k0] || comp[k0] >= 0) continue;
    const cells = [k0];
    comp[k0] = k0;
    for (let h = 0; h < cells.length; h++) {                       // 높이가 6 cm 안으로 이어진 칸 (대각선 포함)
      const k = cells[h], i = k % nx, j = (k - i) / nx;
      for (let dj = -1; dj <= 1; dj++) {
        for (let di = -1; di <= 1; di++) {
          const ii = i + di, jj = j + dj;
          if ((!di && !dj) || ii < 0 || jj < 0 || ii >= nx || jj >= nz) continue;
          const q = jj * nx + ii;
          if (ok[q] && comp[q] < 0 && Math.abs(tops[q] - tops[k]) <= SCAN_TOP.join) { comp[q] = k0; cells.push(q); }
        }
      }
    }
    const area = cells.length * C * C;
    if (area < SCAN_TOP.minArea || area > SCAN_TOP.maxArea) continue;
    // 둘레 10 cm 안에 바닥 가까이까지 내려오는 세운 면 (가구 옆면 · 다리 · 붙은 벽). 없으면 공중에 뜬 면이다 (천장 등)
    let grounded = false;
    const R = SCAN_TOP.ring;
    for (let h = 0; h < cells.length && !grounded; h++) {
      const k = cells[h], i = k % nx, j = (k - i) / nx;
      for (let dj = -R; dj <= R && !grounded; dj++) {
        for (let di = -R; di <= R; di++) {
          const ii = i + di, jj = j + dj;
          if (ii >= 0 && jj >= 0 && ii < nx && jj < nz && lowSide[jj * nx + ii]) { grounded = true; break; }
        }
      }
    }
    if (!grounded) continue;
    const hs = cells.map((k) => tops[k]).sort((a, b) => a - b), top = hs[hs.length >> 1];
    const xs = cells.map((k) => x0 + (k % nx + 0.5) * C), zs = cells.map((k) => z0 + (Math.floor(k / nx) + 0.5) * C);
    const span = (phi, trim) => {                                  // phi 방향으로 돌려 잰 범위 (p: phi 방향, q: 그 직각)
      const c = Math.cos(phi), s = Math.sin(phi), m = cells.length, p = new Float64Array(m), q = new Float64Array(m);
      for (let e = 0; e < m; e++) { p[e] = xs[e] * c + zs[e] * s; q[e] = -xs[e] * s + zs[e] * c; }
      p.sort(); q.sort();
      const a = Math.floor(trim * (m - 1)), b = m - 1 - a;
      const r = { phi, p0: p[a] - C / 2, p1: p[b] + C / 2, q0: q[a] - C / 2, q1: q[b] + C / 2 };
      r.area = (r.p1 - r.p0) * (r.q1 - r.q0);
      return r;
    };
    let best = span(0, 0);
    for (let d = 3; d < 90; d += 3) {
      const r = span(d * D2R, 0);
      if (r.area < best.area) best = r;
    }
    const phi = phi0 != null && span(phi0, 0).area <= best.area * 1.1 ? phi0 : best.phi;
    const r = span(phi, cells.length >= 50 ? SCAN_TOP.trim : 0);
    const c = Math.cos(phi), s = Math.sin(phi), cp = (r.p0 + r.p1) / 2, cq = (r.q0 + r.q1) / 2;
    const mm = (v) => Math.round(v * 1000) / 1000;
    // yaw: 앱(Rect2D)과 같은 돌림 (로컬 x 축 = (cos yaw, -sin yaw) = phi 방향)
    found.push({ x: mm(cp * c - cq * s), z: mm(cp * s + cq * c), yaw: Math.round(-phi / D2R * 10) / 10,
                 width: mm(r.p1 - r.p0), depth: mm(r.q1 - r.q0), top: mm(top), area });
  }
  found.sort((a, b) => b.area - a.area);
  return found.slice(0, SCAN_TOP.max).map(({ area, ...b }, i) => ({ id: 'scan-' + (i + 1), ...b }));
}

function gridIndex(x, z) {
  const g = walkGrid;
  const i = Math.floor((x - g.x0) / g.C), j = Math.floor((z - g.z0) / g.C);
  return i < 0 || j < 0 || i >= g.nx || j >= g.nz ? -1 : j * g.nx + i;
}
// 벽까지 거리 (m). 격자 밖 = 0. 칸 가운데 값 넷을 이어 붙여(쌍선형) 비스듬한 벽을 따라 걸을 때 값이 계단처럼 튀지 않게
function gridDist(x, z) {
  const g = walkGrid;
  if (!g) return Infinity;
  if (gridIndex(x, z) < 0) return 0;
  const fx = (x - g.x0) / g.C - 0.5, fz = (z - g.z0) / g.C - 0.5;
  const i = clamp(Math.floor(fx), 0, g.nx - 2), j = clamp(Math.floor(fz), 0, g.nz - 2);
  const tx = clamp(fx - i, 0, 1), tz = clamp(fz - j, 0, 1), k = j * g.nx + i, D = g.dist;
  return (D[k] * (1 - tx) + D[k + 1] * tx) * (1 - tz) + (D[k + g.nx] * (1 - tx) + D[k + g.nx + 1] * tx) * tz;
}
function isWallAt(x, z) {
  const k = walkGrid ? gridIndex(x, z) : -1;
  return k >= 0 && walkGrid.wall[k] === 1;
}
// 발밑 바닥 높이: 그 칸의 위를 향한 면. 스캔 구멍이면 둘레 칸, 그래도 없으면 room.floorY
function floorAt(x, z) {
  const g = walkGrid;
  if (g) {
    const i = Math.floor((x - g.x0) / g.C), j = Math.floor((z - g.z0) / g.C);
    if (i >= 0 && j >= 0 && i < g.nx && j < g.nz) {
      const v = g.floor[j * g.nx + i];
      if (!Number.isNaN(v)) return v;
      let best = NaN;
      for (let dj = -2; dj <= 2; dj++) {
        for (let di = -2; di <= 2; di++) {
          const ii = i + di, jj = j + dj;
          if (ii < 0 || jj < 0 || ii >= g.nx || jj >= g.nz) continue;
          const u = g.floor[jj * g.nx + ii];
          if (!Number.isNaN(u) && !(best >= u)) best = u;
        }
      }
      if (!Number.isNaN(best)) return best;
    }
  }
  return room ? room.floorY : 0;
}
// 벽에서 멀어지는 방향 (거리 지도의 기울기)
function gridNormal(x, z) {
  const h = walkGrid.C;
  const gx = gridDist(x + h, z) - gridDist(x - h, z), gz = gridDist(x, z + h) - gridDist(x, z - h);
  const l = Math.hypot(gx, gz);
  return l > 1e-9 ? { x: gx / l, z: gz / l } : null;
}
// 벽에서 wallGap 이상 떨어진 가장 가까운 자리 (시작 자리가 벽 속일 때)
function nearestFree(x, z) {
  const g = walkGrid;
  let best = null, bd = Infinity;
  for (let j = 0; j < g.nz; j++) {
    for (let i = 0; i < g.nx; i++) {
      if (g.dist[j * g.nx + i] < WALK.wallGap + 0.1) continue;
      const px = g.x0 + (i + 0.5) * g.C, pz = g.z0 + (j + 0.5) * g.C, dd = (px - x) ** 2 + (pz - z) ** 2;
      if (dd < bd) { bd = dd; best = { x: px, z: pz }; }
    }
  }
  return best;
}

function clampWalkBox() {           // 격자가 없을 때 (방 구조를 아직 모름)
  const m = WALK.wallGap;
  walk.pos.x = clamp(walk.pos.x, room.bboxMin.x + m, room.bboxMax.x - m);
  walk.pos.z = clamp(walk.pos.z, room.bboxMin.z + m, room.bboxMax.z - m);
}

// 바닥과 나란히 (dx, dz) 만큼 걷는다. 벽에서 wallGap 안으로 들어가려 하면 벽 쪽 성분만 빼고(벽을 따라 미끄러짐) 그래도 막히면 멈춘다.
// 이미 벽에 너무 붙어 있으면 멀어지는 쪽으로만 움직일 수 있다. 실제로 움직인 거리를 돌려준다
function moveWalk(dx, dz) {
  const p = walk.pos, len = Math.hypot(dx, dz);
  if (len < 1e-7) return 0;
  if (!walkGrid) { p.x += dx; p.z += dz; clampWalkBox(); return len; }
  const n = Math.max(1, Math.ceil(len / (walkGrid.C * 0.5)));
  let moved = 0;
  for (let s = 0; s < n; s++) {
    let sx = dx / n, sz = dz / n;
    const here = gridDist(p.x, p.z);
    // 벽에서 wallGap 안으로는 들어가지 않는다. 벽을 따라 미끄러질 때는 거리 지도의 작은 흔들림에 걸리지 않게 3 cm 여유를 준다
    const ok = (x, z, slack) => { const v = gridDist(x, z); return v >= WALK.wallGap - slack || v > here + 1e-6; };
    if (!ok(p.x + sx, p.z + sz, 0)) {
      const nn = gridNormal(p.x, p.z) || gridNormal(p.x + sx, p.z + sz);
      if (!nn) break;
      const into = sx * nn.x + sz * nn.z;
      if (into < 0) { sx -= into * nn.x; sz -= into * nn.z; }
      if (Math.hypot(sx, sz) < 1e-7 || !ok(p.x + sx, p.z + sz, 0.03)) break;
    }
    p.x += sx; p.z += sz;
    moved += Math.hypot(sx, sz);
  }
  return moved;
}

// 1인칭 눈 높이: 발밑 바닥 + 눈높이. 문턱 위에서 눈높이를 끝까지 올려도 천장 밖으로 나가지 않게 천장 10 cm 아래까지
const eyeY = () => Math.min(fp.foot + fp.eye, room ? room.ceilingY - 0.1 : Infinity);

function walkStart() {
  const c = roomCenter();
  walk.yaw = 0;
  walk.pitch = -0.15;
  fp.target = null;
  const top = room.ceilingY - room.floorY - 0.15;
  fp.eyeTarget = clamp(fp.eyeTarget, 0.3, Math.max(0.3, top));
  fp.eye = fp.eyeTarget;
  if (walkGrid) {
    // 방 가운데에서 +z 쪽 벽으로 물러나 벽에서 0.6 m 쯤에 서서 방 안(−z)을 본다. 방이 비스듬해도 벽 안에서 시작한다
    let x = c.x, z = c.z;
    if (gridDist(x, z) < WALK.wallGap + 0.1) { const q = nearestFree(x, z); if (q) { x = q.x; z = q.z; } }
    for (let i = 0; i < 2000 && gridDist(x, z + walkGrid.C) >= 0.6; i++) z += walkGrid.C;
    walk.pos.set(x, 0, z);
  } else {
    walk.pos.set(c.x, 0, room.bboxMax.z - 0.4);
    clampWalkBox();
  }
  fp.foot = floorAt(walk.pos.x, walk.pos.z);
  walk.pos.y = eyeY();
}

// force: 같은 모드여도 처음 시점으로 (장면을 새로 열 때 · "초기화"). 앱이 같은 모드를 다시 알려 줘도(더블탭으로 바꾼 뒤) 자리를 지킨다
function setMode(m, force = false) {
  const next = m === 'walk' ? 'walk' : 'overview';   // 'dollhouse' 는 이전 이름 (overview 로 취급)
  const changed = next !== mode;
  mode = next;
  if (!room || (!changed && !force)) return;
  stopWalkInput();
  if (mode === 'walk') {
    controls.enabled = false;
    walkStart();
    camera.fov = FOV_WALK;                         // 확대 · 축소했던 것도 처음으로
    camera.near = 0.05; camera.far = 100; camera.updateProjectionMatrix();
  } else {
    controls.enabled = true;
    camera.fov = FOV_OVERVIEW;
    camera.updateProjectionMatrix();
    const c = orbitHome();
    controls.target.copy(c);
    orbitRoom = null;                              // 돌리는 중심을 새로 잡았다 (지난 자리에서 미끄러뜨리지 않는다)
    const span = Math.max(room.bboxMax.x - room.bboxMin.x, room.bboxMax.z - room.bboxMin.z, 2);
    // 평면뷰: 방 중심 바로 위에서 내려다보며 시작 (한 손가락으로 돌리고 기울이면 입체로 볼 수 있다)
    camera.position.set(c.x, room.ceilingY + span * 1.25 + 1, c.z + 0.001);
    controls.update();
  }
}

// "초기화": 현재 모드의 처음 시점으로
function resetView() { setMode(mode, true); }

// ---- 평면: 카메라가 방 밖으로 나가지 않게 (사용자 12.03)
// 카메라는 늘 방 안(윤곽과 벽선에서 15 cm 안쪽) 위에 있고, 돌리는 중심에서 카메라 쪽으로 곧게 가도 벽선을 넘지 않는다.
// 기울여 옆에서 보려다 벽에 막히면 같은 각도 그대로 돌리는 중심 쪽으로 다가와 방 안에서 옆으로 본다 (사용자 12.04: 예전에는 같은
// 거리에서 위로 세워서 옆에서 볼 수 없었다). 벌리거나 오므려 고른 거리는 기억했다가, 다시 세워 벽에서 멀어지면 천천히 되돌린다.
// 다가오다 1 m 안으로 들어오면 그때는 1 m 를 지키며 위로 세운다. 바닥 1 m 밑으로는 내려가지 않는다 (끝까지 기울여도 바닥에 붙어
// 가구 밑과 바닥의 잡동사니만 보이지 않게, 12.04 휴대폰에서 봄).
// 돌리는 중심은 방 안 바닥(벽에서 20 cm 안쪽)이고, 두 손가락으로 밀면 벽을 따라 미끄러진다.
// 카메라가 천장 높이 근처나 그보다 위면 천장을 잘라 낸다 (updateCeilingCut)
const ORBIT = { inset: 0.2, wall: 0.15, floor: 1.0, near: 1.0 };
// 카메라가 가구 상자 안에 들어가지 않게 그 상자 위로 올려 내려다본다 (사용자 12.04: 높이 띄운 침대 상자 속으로 들어가 분홍 조각만
// 보였다). 상자: 내가 놓은 가구 · 방에 남은 기존 가구(가구 목록) · 방 메시에서 찾은 가구 윗면(scanBoxes). 상자 둘레 12 cm 안에서는
// 윗면 30 cm 위로, 그 밖에서는 멀어질수록 1 m 에 1.5 m 씩 낮아지는 경사를 따라 미리 올라간다 (한 번에 튀어 오르지 않게).
// 띄운 가구 밑(밑면 12 cm 아래)으로는 그대로 지나간다
const CAM_BOX = { side: 0.12, over: 0.3, slope: 1.5 };
const _orbitOff = new THREE.Vector3(), _orbitLast = new THREE.Vector3();
let orbitRoom = null;                    // _orbitLast 를 잡은 방. 방이 바뀌거나 평면을 새로 열면 null
let orbitWantR = 0, orbitSetR = -1;      // 사용자가 고른 거리, 지난 프레임에 둔 거리 (둘이 다르면 사용자가 거리를 바꾼 것)
// 평면에서 돌리는 중심의 첫 자리. 방 범위 가운데가 방 안이 아니면(L자 방의 꺾인 곳 등) 가운데에서 가장 가까운 방 안 자리
function orbitHome() {
  const c = roomCenter(), need = ORBIT.inset + 0.05;
  if (roomClear(c.x, c.z) >= need) return c;
  let best = null, bd = Infinity;
  for (let x = room.bboxMin.x + 0.025; x < room.bboxMax.x; x += 0.05) {
    for (let z = room.bboxMin.z + 0.025; z < room.bboxMax.z; z += 0.05) {
      const d = (x - c.x) ** 2 + (z - c.z) ** 2;
      if (d < bd && roomClear(x, z) >= need) { bd = d; best = [x, z]; }
    }
  }
  if (best) { c.x = best[0]; c.z = best[1]; }
  return c;
}
// 돌리는 중심을 (ax, az) 에서 (bx, bz) 로. 벽에 막히면 남은 만큼을 벽에 나란히 옮긴다
function slideTarget(ax, az, bx, bz) {
  const f = clearRun(ax, az, bx, bz, ORBIT.inset);
  let x = ax + (bx - ax) * f, z = az + (bz - az) * f;
  if (f < 1) {
    const rx = (bx - ax) * (1 - f), rz = (bz - az) * (1 - f), e = 0.02;
    const gx = roomClear(x + e, z) - roomClear(x - e, z), gz = roomClear(x, z + e) - roomClear(x, z - e), gl = Math.hypot(gx, gz);
    if (gl > 1e-9) {
      const ux = gx / gl, uz = gz / gl, dn = Math.min(0, rx * ux + rz * uz);
      const sx = rx - dn * ux, sz = rz - dn * uz, f2 = clearRun(x, z, x + sx, z + sz, ORBIT.inset);
      x += sx * f2; z += sz * f2;
    }
  }
  return [x, z];
}
// (x, y, z) 의 카메라가 가구 상자들을 피하려면 올라가야 할 높이 (가장 높은 것). 올라갈 필요가 없으면 -Infinity
function boxTopAt(x, y, z) {
  let need = -Infinity;
  const test = (cx, cz, yaw, hx, hz, y0, y1) => {
    const top = y1 + CAM_BOX.over;
    if (y < y0 - CAM_BOX.side || y >= top) return;
    const dx = x - cx, dz = z - cz, c = Math.cos(yaw), s = Math.sin(yaw);
    const ex = Math.abs(c * dx - s * dz) - hx - CAM_BOX.side, ez = Math.abs(s * dx + c * dz) - hz - CAM_BOX.side;
    const h = top - Math.hypot(Math.max(0, ex), Math.max(0, ez)) * CAM_BOX.slope;   // 상자(+12 cm)에서 멀어진 만큼 낮게
    if (h > y) need = Math.max(need, h);
  };
  for (const f of furn.values()) {
    const p = f.root.position, d = f.dims;
    test(p.x, p.z, f.root.rotation.y, d.width / 2, d.depth / 2, p.y, p.y + d.height);
  }
  for (const o of sceneObjects.values()) {
    if (removedNow.has(o.objectId)) continue;
    const d = o.dimensions;
    test(o.position.x, o.position.z, (o.rotation?.yaw ?? 0) * D2R, d.width / 2, d.depth / 2,
         o.position.y - d.height / 2, o.position.y + d.height / 2);
  }
  for (const b of scanBoxes || []) test(b.x, b.z, b.yaw * D2R, b.width / 2, b.depth / 2, room.floorY, b.top);
  return need;
}
function keepOrbitInRoom() {
  const t = controls.target;
  let tx = t.x, tz = t.z;
  if (orbitRoom !== room) {
    if (roomClear(tx, tz) < ORBIT.inset) { const h = orbitHome(); tx = h.x; tz = h.z; }
    orbitSetR = -1;                                    // 고른 거리도 새로 잰다
  } else if (tx !== _orbitLast.x || tz !== _orbitLast.z) {
    [tx, tz] = slideTarget(_orbitLast.x, _orbitLast.z, tx, tz);
  }
  const dx = tx - t.x, dy = room.floorY - t.y, dz = tz - t.z;
  if (dx || dy || dz) {                                  // 중심을 옮긴 만큼 카메라도 옮겨 화면이 튀지 않게
    t.set(tx, room.floorY, tz);
    camera.position.x += dx; camera.position.y += dy; camera.position.z += dz;
  }
  _orbitLast.copy(t); orbitRoom = room;
  const off = _orbitOff.copy(camera.position).sub(t), r = off.length();
  if (r < 1e-6) return;
  if (orbitSetR < 0 || Math.abs(r - orbitSetR) > 1e-3) orbitWantR = r;   // 사용자가 거리를 바꿨다 (또는 처음)
  const ux = off.x / r, uy = off.y / r, uz = off.z / r, uh = Math.hypot(ux, uz), want = orbitWantR;
  // 같은 각도로 고른 거리만큼 갔을 때 수평으로 벽선을 넘지 않는 몫
  const f = uh > 1e-6 ? clearRun(t.x, t.z, t.x + ux * want, t.z + uz * want, ORBIT.wall) : 1;
  const keep = Math.min(want, ORBIT.near);
  let nr = want * f, nh, ny;
  if (nr >= keep) {                                    // 같은 각도로 방 안에 드는 데까지 (멀어질 때는 천천히)
    if (nr > r) nr = Math.min(nr, r + Math.max(0.03, (nr - r) * 0.25));
    nh = uh * nr; ny = uy * nr;
  } else {                                             // 벽에 너무 붙는다: keep 거리를 지키며 위로 세운다
    nr = keep;
    nh = Math.min(uh * want * f, nr);
    ny = Math.sqrt(Math.max(0, nr * nr - nh * nh));
  }
  const minY = room.floorY + ORBIT.floor - t.y;
  if (ny < minY) ny = minY;                            // 바닥 1 m 밑으로는 내려가지 않는다
  // 가구 상자 쪽이면 그 자리에서 곧게 위로 (CAM_BOX). 올린 높이에서 다른 상자(위에 얹힌 가구)에 걸리면 한 번 더
  for (let pass = 0; pass < 3; pass++) {
    const k0 = uh > 1e-6 ? nh / uh : 0, need = boxTopAt(t.x + ux * k0, t.y + ny, t.z + uz * k0) - t.y;
    if (!(need > ny + 1e-6)) break;
    ny = need;
  }
  const k = uh > 1e-6 ? nh / uh : 0;
  const nx = ux * k, nz = uz * k;
  if (Math.abs(nx - off.x) > 1e-5 || Math.abs(ny - off.y) > 1e-5 || Math.abs(nz - off.z) > 1e-5) {
    off.set(nx, ny, nz);
    camera.position.copy(t).add(off);
    camera.lookAt(t);
  }
  orbitSetR = off.length();
}
function updateCeilingCut() {
  const cut = room && mode !== 'walk' && camera.position.y > room.ceilingY - 0.3 ? room.ceilingY - 0.12 : 1e6;
  if (ceilingCut.constant !== cut) ceilingCut.constant = cut;
}

// 평면에서 두 번 탭: 그 바닥 자리에서 1인칭으로 (방 밖 · 벽 속이면 처음 자리). 1인칭에서 두 번 탭: 평면으로
function toggleModeAt(e) {
  fp.target = null;
  if (mode === 'walk') {
    setMode('overview');
  } else {
    const p = room ? floorHit(e) : null;
    camera.getWorldDirection(_dir);
    const yaw = Math.atan2(-_dir.x, -_dir.z);
    setMode('walk');
    if (p && gridDist(p.x, p.z) >= WALK.wallGap) {
      walk.pos.x = p.x; walk.pos.z = p.z;
      walk.yaw = yaw;
      fp.foot = floorAt(p.x, p.z);
      walk.pos.y = eyeY();
    }
  }
  post({ type: 'mode', mode });
}

// 평면뷰(조감) 모드: 천장을 걷어낸 것처럼 보이도록 near plane 을 천장 너머로 민다 (스플랫·포인트·메시 공통).
const _dir = new THREE.Vector3();
function updateCutaway() {
  let near = 0.05;
  camera.getWorldDirection(_dir);
  if (_dir.y < -0.05 && camera.position.y > room.ceilingY) {
    near = Math.max(0.05, (camera.position.y - room.ceilingY) / -_dir.y + 0.05);
  }
  if (Math.abs(camera.near - near) > 1e-3) { camera.near = near; camera.far = near + 60; camera.updateProjectionMatrix(); }
}

// ---- 눈높이 · 조작 방식 (앱 → JS)
function setEyeHeight(h) {
  const top = room ? room.ceilingY - room.floorY - 0.15 : 2.5;
  const v = clamp(Number(h) || EYE, 0.3, Math.max(0.3, top));
  if (!fp.passedTwoM && fp.eyeTarget <= 2.0 && v > 2.0 && mode === 'walk') {
    fp.passedTwoM = true;
    walk.pitch = clamp(walk.pitch - 15 * D2R, -PITCH_MAX, PITCH_MAX);
  }
  fp.eyeTarget = v;
}
function setWalkOptions(o = {}) {
  if (o.scheme) fp.scheme = o.scheme === 'B' ? 'B' : 'A';
  if (o.eyeBar != null) eyeBarOn = !!o.eyeBar;
  if (o.eyeHeight != null) {
    setEyeHeight(o.eyeHeight);
    fp.eye = fp.eyeTarget;                          // 처음 값은 바로
  }
}

// ---- 탭 이동: 화면에서 바닥을 탭하면 그 자리까지 걸어간다(바닥에 원 표시). 벽 · 가구를 탭하면 그 0.5 m 앞까지.
// 광선을 2 cm 씩 따라가며 바닥 높이 · 벽 칸 · 가구 상자를 본다 (탭할 때 한 번이라 가볍다)
function obstacleBoxes() {
  const out = [];
  for (const o of sceneObjects.values()) {
    if (removedNow.has(o.objectId) || !o.dimensions || !o.position) continue;
    const dm = o.dimensions, yaw = (o.rotation?.yaw ?? 0) * D2R;
    out.push({ x: o.position.x, z: o.position.z, y0: o.position.y - dm.height / 2, y1: o.position.y + dm.height / 2,
               hx: dm.width / 2, hz: dm.depth / 2, cos: Math.cos(yaw), sin: Math.sin(yaw) });
  }
  return out;
}
function inBoxes(boxes, x, y, z) {
  for (const b of boxes) {
    if (y < b.y0 || y > b.y1) continue;
    const dx = x - b.x, dz = z - b.z;
    if (Math.abs(b.cos * dx - b.sin * dz) <= b.hx && Math.abs(b.sin * dx + b.cos * dz) <= b.hz) return true;
  }
  return false;
}
function walkTargetFrom(e) {
  if (!room) return null;
  setRay(e);
  const o = ray.ray.origin, d = ray.ray.direction;
  const boxes = obstacleBoxes(), foot = fp.foot ?? room.floorY;
  for (let t = 0.15; t < 25; t += 0.02) {
    const x = o.x + d.x * t, y = o.y + d.y * t, z = o.z + d.z * t;
    if (walkGrid && gridIndex(x, z) < 0) return null;
    if (y >= room.ceilingY - 0.02) return null;                 // 천장
    const f = floorAt(x, z);
    if (y <= f + 0.01) return Math.abs(f - foot) <= 0.3 ? { x, z, kind: 'floor' } : null;   // 위를 향한 면이고 바닥 ±30 cm 면 바닥
    // 벽이나 가구를 먼저 맞히면 걷지 않는다. 탭 이동은 바닥을 눌렀을 때만 (AI 팀 12.03, 웹과 같게)
    if ((isWallAt(x, z) && y > f + 0.05) || inBoxes(boxes, x, y, z)) return null;
  }
  return null;
}
function walkTo(t) {
  fp.target = { x: t.x, z: t.z, stuck: 0 };
  if (!fp.ring) {
    fp.ring = new THREE.Mesh(new THREE.RingGeometry(0.15, 0.21, 48),
      new THREE.MeshBasicMaterial({ color: 0xffffff, transparent: true, opacity: 0.9, depthTest: false, side: THREE.DoubleSide }));
    fp.ring.rotation.x = -Math.PI / 2;
    fp.ring.renderOrder = 20;
    scene.add(fp.ring);
  }
  fp.ring.position.set(t.x, floorAt(t.x, t.z) + 0.01, t.z);
  fp.ring.material.opacity = 0.9;
  fp.ring.visible = true;
}

// 매 프레임 (1인칭): 탭 이동 · 조이스틱 · 눈높이 · 발밑 바닥 따라가기
function walkUpdate(now) {
  const dt = clamp((now - (fp.lastT || now)) / 1000, 0, 0.1);
  fp.lastT = now;
  let moving = false;
  if (fp.target) {
    const dx = fp.target.x - walk.pos.x, dz = fp.target.z - walk.pos.z, dist = Math.hypot(dx, dz);
    if (dist < 0.03) fp.target = null;
    else {
      const step = Math.min(dist, Math.min(WALK.speed, 0.4 + dist * 2.5) * dt);    // 다 와 갈수록 천천히
      const moved = moveWalk(dx / dist * step, dz / dist * step);
      if (moved < step * 0.2) { if ((fp.target.stuck += dt) > 0.3) fp.target = null; } else fp.target.stuck = 0;
      moving = true;
    }
  }
  if (fp.stick) {
    const sx = fp.stick.x - fp.stick.cx, sy = fp.stick.y - fp.stick.cy, r = Math.hypot(sx, sy);
    if (r > 6) {
      const k = Math.min(1, r / WALK.stickRadius) * WALK.stickSpeed * dt / r;
      const fwd = -sy * k, side = sx * k;                         // 위로 밀면 앞으로, 옆으로 밀면 게걸음
      moveWalk(-Math.sin(walk.yaw) * fwd + Math.cos(walk.yaw) * side, -Math.cos(walk.yaw) * fwd - Math.sin(walk.yaw) * side);
      moving = true;
    }
  }
  fp.eye += (fp.eyeTarget - fp.eye) * (1 - Math.exp(-dt / 0.1));    // 눈높이는 0.1초쯤에 걸쳐 따라간다
  if (Math.abs(fp.eyeTarget - fp.eye) > 0.003) moving = true;
  const f = floorAt(walk.pos.x, walk.pos.z);
  fp.foot = fp.foot == null ? f : fp.foot + (f - fp.foot) * (1 - Math.exp(-dt / 0.15));
  walk.pos.y = eyeY();
  if (moving) fp.movingUntil = now + 250;
  if (fp.ring?.visible && !fp.target) {                           // 도착하면 원이 사라진다
    fp.ring.material.opacity -= dt * 2.5;
    if (fp.ring.material.opacity <= 0) fp.ring.visible = false;
  }
}

// 움직이는 동안은 픽셀 비율을 잠깐 낮춰 프레임을 지키고 열을 줄인다
const BASE_PR = Math.min(window.devicePixelRatio, 1.5), MOVE_PR = Math.min(BASE_PR, 1);
function updatePixelRatio(now) {
  const want = mode === 'walk' && now < fp.movingUntil ? MOVE_PR : BASE_PR;
  if (Math.abs(renderer.getPixelRatio() - want) > 1e-3) renderer.setPixelRatio(want);
}

// ---- 눈높이 바 (앱이 화면 오른쪽 가장자리에 그리는 세로 바, 11.20)
// 앱(SwiftUI)이 3D 위에 그린 바는 실기기에서 터치를 받지 못하고 뷰어로 넘어온다(바가 안 움직이고 화면이 돌거나 걸어감) →
// 그 자리에서 시작한 손가락은 여기서 가장 먼저(window 캡처) 가로채, 손가락 높이(0 = 아래 ~ 1 = 위)만 앱에 알리고(eye)
// 둘러보기 · 걷기 · 탭 · 가구 끌기 · 조이스틱으로는 넘기지 않는다. 눈높이 계산 · 저장은 앱(SpaceViewerModel.eyeTouch)이 한다.
// 바 자리 = 오른쪽 끝에서 16 px 안쪽 폭 44 px(끝까지 16 px 도 포함), 세로 가운데 40 % — 앱 EyeHeightSlider 와 같음
const EYE_BAR = { inset: 16, width: 44, height: 0.4 };
let eyeBarOn = false;            // 앱이 바를 그릴 때만 (setWalkOptions({ eyeBar: true }))
let eyePointer = null;
function eyeBarRect() {
  const h = innerHeight * EYE_BAR.height;
  return { left: innerWidth - EYE_BAR.inset - EYE_BAR.width, top: (innerHeight - h) / 2, h };
}
function inEyeBar(x, y) {
  if (!eyeBarOn || mode !== 'walk' || !room) return false;
  const r = eyeBarRect();
  return x >= r.left && y >= r.top && y <= r.top + r.h;
}
function eyeFraction(y) {
  const r = eyeBarRect();
  return clamp(1 - (y - r.top) / r.h, 0, 1);
}
window.addEventListener('pointerdown', (e) => {
  if (eyePointer !== null || !inEyeBar(e.clientX, e.clientY)) return;
  eyePointer = e.pointerId;
  e.stopPropagation();
  e.preventDefault();
  post({ type: 'eye', phase: 'began', fraction: eyeFraction(e.clientY) });
}, true);
window.addEventListener('pointermove', (e) => {
  if (e.pointerId !== eyePointer) return;
  e.stopPropagation();
  e.preventDefault();
  post({ type: 'eye', phase: 'moved', fraction: eyeFraction(e.clientY) });
}, true);
const endEye = (e) => {
  if (e.pointerId !== eyePointer) return;
  eyePointer = null;
  e.stopPropagation();
  post({ type: 'eye', phase: 'ended', fraction: eyeFraction(e.clientY) });
};
window.addEventListener('pointerup', endEye, true);
window.addEventListener('pointercancel', endEye, true);

// ---- 1인칭 손가락 조작 (앱 제안 2~4). 탭은 아래 document 처리기(내 가구 고르기와 함께)가 받는다
//  A: 한 손가락 = 둘러보기, 두 손가락 같이 끌기 = 걷기(위 = 앞, 옆 = 게걸음), 핀치 = 화각, 비틀기 = 무시
//  B: 화면 왼쪽 절반에 대면 그 자리에 조이스틱(반경 50 px 에서 최고 속도), 오른쪽 끌기 = 둘러보기(조이스틱과 동시에), 핀치 = 화각
//  두 손가락: 12 px 움직일 때까지 판정을 보류하고, 그동안 쌓인 중점 이동(걷기)과 손가락 사이 거리 변화(핀치) 중 큰 쪽으로 정해
//  손을 뗄 때까지 고정한다. 한 손가락이 두 손가락이 되는 순간 둘러보기를 멈추고 새로 판정한다
const touches = new Map();   // pointerId → { x, y, role: 'look' | 'stick' }
let two = null;              // { mid, spread, acc: { move, zoom }, mode: null | 'move' | 'zoom' }
let gestureLocked = false;   // 두 손가락 조작을 한 뒤에는 손을 다 뗄 때까지 남은 손가락으로 둘러보지 않는다
const lookers = () => [...touches.values()].filter((t) => t.role === 'look');

const stickEls = (() => {
  const mk = (size, css) => {
    const el = document.createElement('div');
    Object.assign(el.style, { position: 'fixed', width: size + 'px', height: size + 'px', marginLeft: -size / 2 + 'px',
                              marginTop: -size / 2 + 'px', borderRadius: '50%', pointerEvents: 'none', display: 'none', zIndex: 5 }, css);
    stage.appendChild(el);
    return el;
  };
  return { base: mk(WALK.stickRadius * 2, { border: '2px solid rgba(255,255,255,.55)', background: 'rgba(0,0,0,.18)' }),
           knob: mk(44, { background: 'rgba(255,255,255,.8)' }) };
})();
function drawStick() {
  const s = fp.stick, show = !!s;
  stickEls.base.style.display = stickEls.knob.style.display = show ? 'block' : 'none';
  if (!show) return;
  const dx = s.x - s.cx, dy = s.y - s.cy, r = Math.hypot(dx, dy), k = r > WALK.stickRadius ? WALK.stickRadius / r : 1;
  Object.assign(stickEls.base.style, { left: s.cx + 'px', top: s.cy + 'px' });
  Object.assign(stickEls.knob.style, { left: s.cx + dx * k + 'px', top: s.cy + dy * k + 'px' });
}
function stopWalkInput() {
  touches.clear();
  two = null;
  gestureLocked = false;
  fp.stick = null;
  fp.target = null;
  drawStick();
  if (fp.ring) fp.ring.visible = false;
}

function zoomWalk(ratio) {            // ratio > 1 = 오므림(넓게), < 1 = 벌림(가깝게)
  const fov = clamp(camera.fov * ratio, FOV_MIN, FOV_MAX);
  if (Math.abs(fov - camera.fov) > 1e-3) { camera.fov = fov; camera.updateProjectionMatrix(); }
}

cvs.addEventListener('pointerdown', (e) => {
  if (mode !== 'walk' || drag) return;
  const role = fp.scheme === 'B' && !fp.stick && e.clientX < innerWidth / 2 ? 'stick' : 'look';
  touches.set(e.pointerId, { x: e.clientX, y: e.clientY, role });
  if (role === 'stick') {
    fp.stick = { id: e.pointerId, cx: e.clientX, cy: e.clientY, x: e.clientX, y: e.clientY };
    fp.target = null;
    drawStick();
  }
  const n = lookers().length;
  two = n === 2 ? { mid: null, spread: null, acc: { move: 0, zoom: 0 }, mode: null } : null;
});
cvs.addEventListener('pointermove', (e) => {
  if (mode !== 'walk' || drag || !room) return;
  const t = touches.get(e.pointerId);
  if (!t) return;
  const dx = e.clientX - t.x, dy = e.clientY - t.y;
  t.x = e.clientX; t.y = e.clientY;
  if (t.role === 'stick') {
    fp.stick.x = e.clientX; fp.stick.y = e.clientY;
    drawStick();
    return;
  }
  const looks = lookers();
  if (looks.length === 1) {
    if (gestureLocked) return;
    const k = 0.005 * camera.fov / FOV_WALK;          // 확대했을 때는 천천히 돈다
    walk.yaw += dx * k;
    walk.pitch = clamp(walk.pitch + dy * k, -PITCH_MAX, PITCH_MAX);
    return;
  }
  if (looks.length !== 2 || !two) return;
  const [a, b] = looks;
  const mid = { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 }, spread = Math.hypot(a.x - b.x, a.y - b.y);
  if (two.mid) {
    const mx = mid.x - two.mid.x, my = mid.y - two.mid.y, ds = spread - two.spread;
    if (!two.mode) {
      two.acc.move += Math.hypot(mx, my);
      two.acc.zoom += Math.abs(ds);
      if (two.acc.move + two.acc.zoom >= WALK.twoDecide) {
        two.mode = fp.scheme === 'B' || two.acc.zoom > two.acc.move ? 'zoom' : 'move';   // B 는 걷기를 조이스틱으로 하므로 핀치만
        gestureLocked = true;
      }
    }
    if (two.mode === 'move') {
      fp.target = null;
      const fw = -my * 0.01, sd = mx * 0.01;           // 위로 밀면 앞으로, 옆으로 밀면 게걸음 (1 px = 1 cm)
      moveWalk(-Math.sin(walk.yaw) * fw + Math.cos(walk.yaw) * sd, -Math.cos(walk.yaw) * fw - Math.sin(walk.yaw) * sd);
      fp.movingUntil = performance.now() + 250;
    } else if (two.mode === 'zoom' && spread > 10) {
      zoomWalk(two.spread / spread);
    }
  }
  two.mid = mid;
  two.spread = spread;
});
const endTouch = (e) => {
  const t = touches.get(e.pointerId);
  touches.delete(e.pointerId);
  if (t?.role === 'stick') { fp.stick = null; drawStick(); }
  if (lookers().length !== 2) two = null;
  if (!touches.size) gestureLocked = false;
};
cvs.addEventListener('pointerup', endTouch);
cvs.addEventListener('pointercancel', endTouch);
// 트랙패드 · 마우스 휠 (시뮬레이터 · Mac 디버깅): 아래로 굴리면 넓게
cvs.addEventListener('wheel', (e) => {
  if (mode !== 'walk' || !room) return;
  e.preventDefault();
  zoomWalk(Math.exp(e.deltaY * 0.002));
}, { passive: false });

// 탭 (아래 document 처리기가 부른다): 두 번 탭 = 1인칭 ↔ 평면, 내 가구 = 고르기, 그 밖 = 고르기 풀고 (1인칭이면) 그 자리로 걷기
let lastTap = null;
function onTap(e, fid) {
  const now = performance.now();
  const dbl = !!lastTap && now - lastTap.t < 300 && Math.hypot(e.clientX - lastTap.x, e.clientY - lastTap.y) < 30;
  lastTap = dbl ? null : { t: now, x: e.clientX, y: e.clientY };
  if (dbl) { toggleModeAt(e); return; }
  if (fid) { select(fid); return; }
  select(null);
  if (mode === 'walk' && !fp.stick) {
    const t = walkTargetFrom(e);
    if (t) walkTo(t);
  }
}


// ---------------------------------------------------------------- furniture
const ray = new THREE.Raycaster(), ndc = new THREE.Vector2();
ray.params.Line.threshold = 0.01;     // 기본값 1 m 이면 가구 근처 터치가 모두 드래그로 잡힌다
const floorPlane = new THREE.Plane(new THREE.Vector3(0, 1, 0), 0);
let drag = null, down = null, lastSent = 0;

function setRay(e) {
  const r = cvs.getBoundingClientRect();
  ndc.set(((e.clientX - r.left) / r.width) * 2 - 1, -((e.clientY - r.top) / r.height) * 2 + 1);
  ray.setFromCamera(ndc, camera);
}
let pickPoint = null;                 // pickFurniture 가 가구에 닿은 곳 (끌기 면을 고를 때 쓴다)
function pickFurniture(e) {
  setRay(e);
  pickPoint = null;
  for (const h of ray.intersectObjects(furnGroup.children, true)) {
    let o = h.object;
    while (o && !o.userData.fid) o = o.parent;
    if (o) { pickPoint = h.point.clone(); return o.userData.fid; }
  }
  return null;
}
// y: 그 높이의 수평면 (기본: 바닥). 띄운 가구는 그 밑면 높이에서 끌어야 손가락 밑에 그대로 따라온다
function floorHit(e, y = room.floorY) {
  setRay(e);
  floorPlane.constant = -y;
  const p = new THREE.Vector3();
  return ray.ray.intersectPlane(floorPlane, p) ? p : null;
}
// 끌 때 쓸 수평면: 손가락이 가구에 닿은 점의 높이 → 가구 밑면 → 윗면 → 바닥 순서로, 카메라 높이에서 30 cm 넘게
// 떨어져 있고 손가락이 그 점 가까이(카메라에서 닿은 점까지 수평 거리의 1.5배 + 1 m 안)에서 닿는 첫 면.
// 카메라 높이에 가까운 면은 화면에서 납작해, 먼 곳에서 닿는 면은 손가락이 조금만 움직여도 가구가 멀리 튄다
// (1인칭으로 옷장 문을 잡을 때 바닥 면은 수십 m 밖에서 닿는다). 없으면 그 가운데 카메라 높이에서 가장 먼 면, 그것도 없으면 끌지 않는다
function dragPlane(e, f) {
  const y = f.root.position.y, cy = camera.position.y, c = camera.position;
  const hd = (p) => Math.hypot(p.x - c.x, p.z - c.z);
  const reach = pickPoint ? 1.5 * hd(pickPoint) + 1 : Infinity;
  const cand = [...(pickPoint ? [pickPoint.y] : []), y, y + f.dims.height, room.floorY];
  let best = null;
  for (const py of cand) {
    const p = floorHit(e, py);
    if (!p || hd(p) > reach) continue;
    if (Math.abs(cy - py) >= 0.3) return { planeY: py, p };
    if (Math.abs(cy - py) >= 0.05 && (!best || Math.abs(cy - py) > Math.abs(cy - best.planeY))) best = { planeY: py, p };
  }
  return best;
}
// 방 범위 안으로 (지평선 근처를 끌어도 가구가 방 밖 멀리 날아가지 않게)
function clampToRoom(p) {
  if (!room?.bboxMin || !room?.bboxMax) return p;
  p.x = Math.min(Math.max(p.x, room.bboxMin.x), room.bboxMax.x);
  p.z = Math.min(Math.max(p.z, room.bboxMin.z), room.bboxMax.z);
  return p;
}
function sendTransform(id, final) {
  const f = furn.get(id);
  if (!f) return;
  post({ type: 'transform', id, x: f.root.position.x, z: f.root.position.z, yaw: f.root.rotation.y / D2R, final });
}

// document 캡처 단계에서 먼저 받는다. 이미 고른 내 가구 위에서 시작한 한 손가락만 '끌어서 옮기기',
// 그 밖(고르지 않은 가구 포함)은 카메라 조작으로 넘긴다 → 가구가 화면을 덮어도 둘러보기 · 확대 · 축소가 막히지 않는다.
// 짧게 탭하면 그 가구를 고르고(새로 놓은 가구는 이미 골라져 있다), 빈 곳을 탭하면 선택을 푼다
const fingers = new Set();
document.addEventListener('pointerdown', (e) => {
  if (!room || e.target !== cvs) return;
  fingers.add(e.pointerId);
  const id = pickFurniture(e);
  if (id && id === selected && fingers.size === 1) {
    const f = furn.get(id), hit = dragPlane(e, f);
    if (hit) {
      // 터치한 곳과 가구 중심의 차이를 지키며 끈다 (닿는 면이 없으면 끌지 않는다: 가구가 멀리 튀지 않게)
      drag = { id, pid: e.pointerId, planeY: hit.planeY, off: f.root.position.clone().sub(hit.p) };
      controls.enabled = false;
      e.stopPropagation();
    } else {
      down = fingers.size === 1 ? { x: e.clientX, y: e.clientY, t: performance.now(), id } : null;
    }
  } else {
    down = fingers.size === 1 ? { x: e.clientX, y: e.clientY, t: performance.now(), id } : null;
  }
}, true);


document.addEventListener('pointermove', (e) => {
  if (!drag || e.pointerId !== drag.pid) return;
  const f = furn.get(drag.id);
  const p = f ? floorHit(e, drag.planeY) : null;
  if (p) {
    clampToRoom(p.add(drag.off));
    f.root.position.set(snap(p.x, SNAP_POS), f.root.position.y, snap(p.z, SNAP_POS));   // 띄운 높이는 그대로 (높이는 앱의 위 · 아래 버튼)
    const now = performance.now();
    if (now - lastSent > 50) { lastSent = now; sendTransform(drag.id, false); }
  }
  e.stopPropagation();
}, true);

document.addEventListener('pointerup', (e) => {
  fingers.delete(e.pointerId);
  if (drag && e.pointerId === drag.pid) {
    sendTransform(drag.id, true);
    drag = null;
    controls.enabled = mode !== 'walk';
    e.stopPropagation();
    return;
  }
  if (down && Math.hypot(e.clientX - down.x, e.clientY - down.y) <= WALK.tapMove && performance.now() - down.t <= WALK.tapMs) {
    onTap(e, down.id);
  }
  down = null;
}, true);
document.addEventListener('pointercancel', (e) => {
  fingers.delete(e.pointerId);
  down = null;
  if (drag && e.pointerId === drag.pid) {
    sendTransform(drag.id, true);
    drag = null;
    controls.enabled = mode !== 'walk';
  }
}, true);

function fitToDims(model, d) {
  // AI 가 준 실제 치수(dims)에 모델 크기를 정확히 맞춘다 → 보이는 크기 = 충돌 판정 크기
  const s = new THREE.Box3().setFromObject(model).getSize(new THREE.Vector3());
  if (s.x > 1e-6 && s.y > 1e-6 && s.z > 1e-6) model.scale.multiply(new THREE.Vector3(d.width / s.x, d.height / s.y, d.depth / s.z));
  const b = new THREE.Box3().setFromObject(model), c = b.getCenter(new THREE.Vector3());
  model.position.sub(new THREE.Vector3(c.x, b.min.y, c.z));   // 바닥 중심을 원점으로
}

async function addFurniture(f) {
  const token = { gen: loadGen };             // 이 장면에서 시작한 불러오기 (앞 장면 것은 끝나도 버린다)
  furnLoading.set(f.id, token);               // (기다리는 동안 온 위치 · 높이도 받아 두고, 같은 가구를 다시 넣거나 빼면 이것은 버린다)
  const live = () => furnLoading.get(f.id) === token && token.gen === loadGen;
  try {
    await sceneClear;                         // 장면이 앞 장면을 다 치운 뒤에 놓는다
    if (!live()) { if (furnLoading.get(f.id) === token) furnLoading.delete(f.id); return; }
    removeFurniture(f.id, false);
    const root = new THREE.Group();
    root.userData.fid = f.id;
    let model;
    if (f.url === 'box') {
      model = furnitureModel(f.kind, f.dims, true);      // GLB 없이 치수대로 (데모 가구)
    } else {
      const gltf = await (await gltfLoaderWithDecoders()).loadAsync(f.url);
      model = gltf.scene;
      if (!live()) {                          // 그 사이 다시 넣었거나 뺐거나 장면이 바뀌었다
        if (furnLoading.get(f.id) === token) furnLoading.delete(f.id);
        disposeTree(model);
        return;
      }
      fitToDims(model, f.dims);
    }
    furnLoading.delete(f.id);
    // 불러오는 동안 앱이 보낸 마지막 위치 · 높이 (옮기기 · 높이 버튼 · 새 천장에 맞춘 높이)가 있으면 그것으로
    const pend = token.pending;
    if (pend) Object.assign(f, { x: pend.x, z: pend.z, yaw: pend.yaw, ...(typeof pend.elevation === 'number' ? { elevation: pend.elevation } : {}) });
    root.add(model);
    const pad = new THREE.Mesh(
      new THREE.PlaneGeometry(f.dims.width, f.dims.depth),
      new THREE.MeshBasicMaterial({ color: GREEN, transparent: true, opacity: 0.3, depthWrite: false, side: THREE.DoubleSide }),
    );
    pad.rotation.x = -Math.PI / 2;
    pad.position.y = 0.01;
    const lines = box(f.dims, GREEN);
    lines.position.y = f.dims.height / 2;
    const lb = label(f.label || '가구', 'furn');
    lb.position.y = f.dims.height + 0.1;
    // 띄워 놓은 가구(벽 선반 · 책상 위 스탠드): 바닥에 옅은 발자국 + 바닥까지 세로선 → 위에서 봐도 높이와 자리가 보인다
    const shadow = new THREE.Mesh(
      new THREE.PlaneGeometry(f.dims.width, f.dims.depth),
      new THREE.MeshBasicMaterial({ color: GREEN, transparent: true, opacity: 0.12, depthWrite: false, side: THREE.DoubleSide }),
    );
    shadow.rotation.x = -Math.PI / 2;
    const stem = new THREE.Line(new THREE.BufferGeometry().setFromPoints([new THREE.Vector3(0, 0, 0), new THREE.Vector3(0, -1, 0)]),
                                new THREE.LineBasicMaterial({ color: GREEN, transparent: true, opacity: 0.7 }));
    // 바닥 표시는 고르는 대상이 아니다: 띄운 가구 밑 바닥을 탭하면 걸어가기 · 둘러보기 (가구는 제 높이에서 고른다)
    shadow.raycast = () => {};
    stem.raycast = () => {};
    root.add(pad, lines, lb, shadow, stem);
    // 띄운 높이는 앱이 정한 그대로 (setFurnitureTransform 과 같다). 받침 없는 가구는 앱이 천장 아래로 맞춰 보내고
    // (clampElevation · .bounds), 받침 위의 가구는 천장을 넘어도 받침 위에 둔다: 여기서 깎으면 앱과 달리 받침 속에 그려진다
    root.position.set(f.x, (room ? room.floorY : 0) + Math.max(0, f.elevation || 0), f.z);
    root.rotation.y = (f.yaw || 0) * D2R;
    furnGroup.add(root);
    furn.set(f.id, { root, pad, lines, label: lb, dims: f.dims, shadow, stem });
    placeFloorMarks(furn.get(f.id));
    select(f.id);
    post({ type: 'furnitureLoaded', id: f.id });
  } catch (e) {
    if (furnLoading.get(f.id) === token) furnLoading.delete(f.id);
    post({ type: 'error', message: '가구 모델 로딩 실패: ' + (e?.message || e) });
  }
}

function setFurnitureState(id, ok) {
  const f = furn.get(id);
  if (!f) return;
  const c = ok ? GREEN : RED;
  f.pad.material.color.setHex(c);
  f.lines.material.color.setHex(c);
  f.shadow?.material.color.setHex(c);
  f.stem?.material.color.setHex(c);
  f.label.element.classList.toggle('bad', !ok);
}

// elevation: 바닥에서 가구 밑면까지 (m). 없으면 지금 높이 그대로
function setFurnitureTransform(id, x, z, yaw, elevation) {
  const f = furn.get(id);
  if (!f) {
    const t = furnLoading.get(id);              // 아직 불러오는 중: 다 불러온 뒤에 적용한다
    if (t) t.pending = { x, z, yaw, elevation: typeof elevation === 'number' ? elevation : t.pending?.elevation };
    return;
  }
  const floor = room ? room.floorY : 0;
  const y = typeof elevation === 'number' ? floor + elevation : f.root.position.y;
  f.root.position.set(x, y, z);
  f.root.rotation.y = yaw * D2R;
  placeFloorMarks(f);
}

// 띄운 가구의 바닥 발자국 · 세로선: 바닥에 있으면 숨기고, 떠 있으면 바닥까지 늘린다 (root 좌표: 밑면이 0)
function placeFloorMarks(f) {
  if (!f || !f.shadow) return;
  const lift = f.root.position.y - (room ? room.floorY : 0);
  const up = lift > 0.005;
  f.shadow.visible = up;
  f.stem.visible = up;
  f.shadow.position.y = -lift + 0.01;
  f.stem.scale.y = Math.max(lift, 1e-3);
}

function removeFurniture(id, cancelLoad = true) {
  if (cancelLoad) furnLoading.delete(id);     // 불러오는 중이면 그것도 버린다 (앱이 뺀 경우)
  const f = furn.get(id);
  if (!f) return;
  removeLabels(f.root);
  furnGroup.remove(f.root);
  disposeTree(f.root);
  furn.delete(id);
  if (selected === id) select(null);
}

function select(id) {
  selected = id && furn.has(id) ? id : null;
  for (const [fid, f] of furn) f.pad.material.opacity = fid === selected ? 0.5 : 0.25;
  post({ type: 'select', id: selected });
}

// ---------------------------------------------------------------- object / overlay state
function setObjectOwnership(id, type) {
  objectViz.get(id)?.lines.material.color.setHex(ownColor(type));
}

function setRemovedObjects(ids) {
  const s = new Set(ids || []);
  removedNow = s;
  for (const [id, v] of objectViz) { v.lines.visible = !s.has(id); v.label.visible = !s.has(id); }
  for (const [id, m] of objectMeshes) m.visible = !s.has(id);
  applyScanMask(scanHiddenIds(s));
}

function setOverlay(on) {
  overlayOn = !!on;
  overlay.visible = overlayOn;
  // CSS 라벨은 부모 visible 을 따르지 않는 버전이 있어 직접 숨긴다
  overlay.traverse((o) => { if (o.isCSS2DObject) o.element.style.visibility = overlayOn ? '' : 'hidden'; });
}

// ---------------------------------------------------------------- 가구 사진 (가구 구분 · 가구 빼기 목록의 작은 그림)
// 같은 종류가 둘 이상이면(수납장 2개) 이름 · 치수만으로는 어느 가구인지 모른다 (실서버 시험 매물, 11.19).
// 방 안에서 그 가구를 비춘 그림을 가구마다 만들어 앱에 보낸다 → { type: 'objectShots', shots: { objectId: 'data:image/jpeg;base64,…' } }
// 화면 캔버스를 잠깐 작은 크기로 바꿔 그리고 곧바로 읽은 뒤 되돌린다. 한 번의 JS 실행 안에서 끝나므로 화면에는 나타나지 않는다.
// 사진에서는 뺀 가구도 잠깐 되살리고, 치수선 · 내가 놓은 가구는 감추고, 찍는 가구만 노란 상자로 표시한다.
const SHOT_COLOR = 0xffcc00;

// 세계 좌표 점 → 가구 상자(yaw 회전)의 자기 좌표
function toBoxLocal(p, q) {
  const yaw = (q.rotation?.yaw ?? 0) * D2R, cs = Math.cos(yaw), sn = Math.sin(yaw);
  const x = p.x - q.position.x, z = p.z - q.position.z;
  return new THREE.Vector3(x * cs - z * sn, p.y - q.position.y, x * sn + z * cs);
}
// 바닥에서 본 가구 자리(가로 · 깊이) 안인가. 사람이 설 수 없는 자리 (침대 위 · 옷장 속)
function onFootprint(p, q, pad = 0) {
  const l = toBoxLocal(p, q), d = q.dimensions;
  return Math.abs(l.x) < d.width / 2 + pad && Math.abs(l.z) < d.depth / 2 + pad;
}
// a → b 선분이 가구 상자를 지나는가. 상자를 5 cm 줄여서 본다 (바로 붙어 있는 이웃 가구는 가림으로 치지 않는다)
function segmentHitsBox(a, b, q, shrink = 0.05) {
  const la = toBoxLocal(a, q), lb = toBoxLocal(b, q), d = q.dimensions;
  const half = [d.width / 2, d.height / 2, d.depth / 2].map((v) => Math.max(v - shrink, 0.01));
  const o = [la.x, la.y, la.z], v = [lb.x - la.x, lb.y - la.y, lb.z - la.z];
  let t0 = 0, t1 = 1;
  for (let i = 0; i < 3; i++) {
    if (Math.abs(v[i]) < 1e-9) { if (Math.abs(o[i]) > half[i]) return false; continue; }
    let ta = (-half[i] - o[i]) / v[i], tb = (half[i] - o[i]) / v[i];
    if (ta > tb) [ta, tb] = [tb, ta];
    t0 = Math.max(t0, ta);
    t1 = Math.min(t1, tb);
    if (t0 > t1) return false;
  }
  return true;
}

// 바닥에서 본 선분 ab 와 cd 가 서로 가로지르는가
function segmentsCross(ax, az, bx, bz, cx, cz, dx, dz) {
  const d1 = (dx - cx) * (az - cz) - (dz - cz) * (ax - cx), d2 = (dx - cx) * (bz - cz) - (dz - cz) * (bx - cx);
  const d3 = (bx - ax) * (cz - az) - (bz - az) * (cx - ax), d4 = (bx - ax) * (dz - az) - (bz - az) * (dx - ax);
  return d1 * d2 < 0 && d3 * d4 < 0;
}
// a → b 사이에 벽이 있는가 (방 밖에서 들여다보거나 ㄱ자 방의 벽 너머를 찍지 않게). 벽 끝 10 cm 는 모서리라 뺀다
function crossesWall(a, b) {
  for (const w of room.walls || []) {
    const [x0, z0] = w.from, [x1, z1] = w.to, len = Math.hypot(x1 - x0, z1 - z0);
    if (len < 0.3) continue;
    const ux = ((x1 - x0) / len) * 0.1, uz = ((z1 - z0) / len) * 0.1;
    if (segmentsCross(a.x, a.z, b.x, b.z, x0 + ux, z0 + uz, x1 - ux, z1 - uz)) return true;
  }
  return false;
}

// 바닥 평면에서 c 로부터 dv 방향으로 가다 처음 만나는 벽까지의 거리 (벽 정보가 없거나 안 만나면 Infinity)
function distToWall(c, dv) {
  let best = Infinity;
  for (const w of room.walls || []) {
    const [x0, z0] = w.from, [x1, z1] = w.to, ex = x1 - x0, ez = z1 - z0;
    const den = dv.x * ez - dv.y * ex;
    if (Math.abs(den) < 1e-9) continue;
    const qx = x0 - c.x, qz = z0 - c.z;
    const t = (qx * ez - qz * ex) / den, u = (qx * dv.y - qz * dv.x) / den;
    if (t > 0 && u >= -0.02 && u <= 1.02) best = Math.min(best, t);
  }
  return best;
}

// 가구를 어디서 볼까: 방 가운데 쪽에서, 가구가 화면의 절반쯤 차는 거리(둘레가 보여야 어느 벽 · 어느 가구 옆인지 안다).
// 방 밖으로는 나가지 않고, 다른 가구 속 · 다른 가구에 가리는 자리는 덜 고른다. 가까이 붙을 수밖에 없으면 화각을 넓힌다
function shotView(o, aspect) {
  const d = o.dimensions, c = new THREE.Vector3(o.position.x, o.position.y, o.position.z);
  const r = 0.5 * Math.hypot(d.width, d.height, d.depth) || 0.5;
  const half0 = 30 * D2R;                                                   // 기본 세로 화각 60°
  const halfShort = aspect >= 1 ? half0 : Math.atan(Math.tan(half0) * aspect);
  const want = Math.max((r / Math.sin(halfShort)) * 1.35, 1.2);
  const m = 0.15, lo = room.bboxMin, hi = room.bboxMax;
  // 사람 눈높이쯤(1.25~1.7 m)에서 가구 윗면이 조금 보이게
  const eyeY = Math.min(clamp(o.position.y + d.height / 2 + 0.3, room.floorY + 1.25, room.floorY + 1.7), room.ceilingY - 0.12);
  const rc = roomCenter(), toC = new THREE.Vector2(rc.x - c.x, rc.z - c.z);
  const hasC = toC.lengthSq() > 0.04;
  if (hasC) toC.normalize();
  const dirs = hasC ? [toC.clone()] : [];
  for (let k = 0; k < 16; k++) dirs.push(new THREE.Vector2(Math.cos((k * Math.PI) / 8), Math.sin((k * Math.PI) / 8)));
  let best = null;
  for (const dv of dirs) {
    // 방 안에 머무는 데까지만 물러난다: 벽 30 cm 앞 (방이 비스듬하면 축에 맞춘 범위만으로는 벽 밖으로 나간다, 11.19 실서버 매물 침대 사진)
    let t = Math.min(want, distToWall(c, dv) - 0.3);
    if (dv.x > 1e-6) t = Math.min(t, (hi.x - m - c.x) / dv.x); else if (dv.x < -1e-6) t = Math.min(t, (lo.x + m - c.x) / dv.x);
    if (dv.y > 1e-6) t = Math.min(t, (hi.z - m - c.z) / dv.y); else if (dv.y < -1e-6) t = Math.min(t, (lo.z + m - c.z) / dv.y);
    t = Math.max(t, 0);
    const pos = new THREE.Vector3(c.x + dv.x * t, eyeY, c.z + dv.y * t);
    let score = t / want + (hasC ? 0.25 * dv.dot(toC) : 0);
    if (crossesWall(pos, c)) score -= 3;
    for (const q of sceneObjects.values()) {
      if (q.objectId === o.objectId) continue;
      if (onFootprint(pos, q, 0.15)) score -= 1;                            // 다른 가구 위 · 속 (사람이 설 수 없는 자리)
      else if (segmentHitsBox(pos, c, q)) score -= 0.6;                     // 다른 가구에 가림
    }
    if (!best || score > best.score) best = { score, pos };
  }
  const dist = Math.max(best.pos.distanceTo(c), 0.05);
  const need = Math.min(Math.asin(Math.min(1, r / dist)) / 0.8, 50 * D2R); // 가구가 화면 짧은 쪽의 80% 안에 들게
  const short = Math.max(halfShort, need);
  const halfV = aspect >= 1 ? short : Math.atan(Math.tan(short) / aspect);
  return { pos: best.pos, target: c, fov: Math.min((2 * halfV) / D2R, 100) };
}

// 가구 상자의 모서리 12개를 사진 위에 굵게 긋는다 (가려진 모서리도 그어서 어디까지가 그 가구인지 보이게)
const BOX_EDGES = [[0, 1], [1, 3], [3, 2], [2, 0], [4, 5], [5, 7], [7, 6], [6, 4], [0, 4], [1, 5], [2, 6], [3, 7]];
function strokeBox(ctx, o, w, h) {
  const d = o.dimensions, yaw = (o.rotation?.yaw ?? 0) * D2R, cs = Math.cos(yaw), sn = Math.sin(yaw);
  const pts = [];
  for (let i = 0; i < 8; i++) {
    const lx = (i & 1 ? 0.5 : -0.5) * d.width, ly = (i & 2 ? 0.5 : -0.5) * d.height, lz = (i & 4 ? 0.5 : -0.5) * d.depth;
    const v = new THREE.Vector3(o.position.x + lx * cs + lz * sn, o.position.y + ly, o.position.z - lx * sn + lz * cs);
    const behind = v.clone().applyMatrix4(camera.matrixWorldInverse).z > -0.01;      // 카메라 뒤
    v.project(camera);
    pts.push(behind ? null : [(v.x + 1) * 0.5 * w, (1 - v.y) * 0.5 * h]);
  }
  const lw = Math.max(2, Math.round(w / 140));
  for (const [color, width] of [['rgba(0,0,0,0.55)', lw + 2], ['#ffcc00', lw]]) {
    ctx.strokeStyle = color;
    ctx.lineWidth = width;
    ctx.lineJoin = 'round';
    ctx.lineCap = 'round';
    ctx.beginPath();
    for (const [a, b] of BOX_EDGES) {
      if (!pts[a] || !pts[b]) continue;
      ctx.moveTo(pts[a][0], pts[a][1]);
      ctx.lineTo(pts[b][0], pts[b][1]);
    }
    ctx.stroke();
  }
}

function objectShots(ids, w = 480, h = 360) {
  const list = (ids && ids.length ? ids : [...sceneObjects.keys()]).map((id) => sceneObjects.get(id)).filter(Boolean);
  const shots = {};
  if (!room || !list.length) { post({ type: 'objectShots', shots }); return; }
  const size = renderer.getSize(new THREE.Vector2()), pr = renderer.getPixelRatio();
  const saved = { pos: camera.position.clone(), quat: camera.quaternion.clone(), fov: camera.fov, aspect: camera.aspect,
                  near: camera.near, far: camera.far, overlay: overlay.visible, furn: furnGroup.visible, cut: ceilingCut.constant };
  ceilingCut.constant = 1e6;
  const removedBefore = [...removedNow];
  const unit = new THREE.BoxGeometry(1, 1, 1);
  const hl = new THREE.Mesh(unit, new THREE.MeshBasicMaterial({ color: SHOT_COLOR, transparent: true, opacity: 0.15, depthWrite: false }));
  hl.renderOrder = 9;
  const out = document.createElement('canvas');                              // WebGL 그림 + 굵은 테두리를 여기에 그려 JPEG 로
  out.width = w;
  out.height = h;
  const ctx = out.getContext('2d');
  try {
    setRemovedObjects([]);
    overlay.visible = false;
    furnGroup.visible = false;
    scene.add(hl);
    renderer.setPixelRatio(1);
    renderer.setSize(w, h, false);
    for (const o of list) {
      const v = shotView(o, w / h), d = o.dimensions;
      hl.position.set(o.position.x, o.position.y, o.position.z);
      hl.rotation.set(0, (o.rotation?.yaw ?? 0) * D2R, 0);
      hl.scale.set(d.width + 0.04, d.height + 0.04, d.depth + 0.04);
      camera.position.copy(v.pos);
      camera.up.set(0, 1, 0);
      camera.lookAt(v.target);
      camera.fov = v.fov;
      camera.aspect = w / h;
      camera.near = 0.03;
      camera.far = 100;
      camera.updateProjectionMatrix();
      updatePointSize();
      renderer.render(scene, camera);
      try {
        ctx.drawImage(cvs, 0, 0, w, h);
        strokeBox(ctx, o, w, h);
        shots[o.objectId] = out.toDataURL('image/jpeg', 0.82);
      } catch (e) { console.warn('가구 사진을 만들지 못했습니다', o.objectId, e); }
    }
  } finally {
    scene.remove(hl);
    unit.dispose();
    hl.material.dispose();
    renderer.setPixelRatio(pr);
    renderer.setSize(size.x, size.y, false);
    camera.position.copy(saved.pos);
    camera.quaternion.copy(saved.quat);
    Object.assign(camera, { fov: saved.fov, aspect: saved.aspect, near: saved.near, far: saved.far });
    camera.updateProjectionMatrix();
    updatePointSize();
    overlay.visible = saved.overlay;
    furnGroup.visible = saved.furn;
    ceilingCut.constant = saved.cut;
    setRemovedObjects(removedBefore);
    renderer.render(scene, camera);                                          // 이 JS 실행이 끝나기 전에 화면을 원래 모습으로
  }
  post({ type: 'objectShots', shots });
}

// ---------------------------------------------------------------- loop / resize
window.addEventListener('resize', () => {
  camera.aspect = innerWidth / innerHeight;
  camera.updateProjectionMatrix();
  renderer.setSize(innerWidth, innerHeight);
  labels.setSize(innerWidth, innerHeight);
});

// 라벨 겹침 줄이기: 화면에서 겹치는 라벨은 가까운 것을 그대로 두고, 먼 것을 겹치지 않는 자리까지 아래로 민다.
// 매 프레임 CSS2DRenderer 가 자리를 잡은 뒤에 돈다(그 transform 뒤에 translateY 를 덧붙이고, 다음 프레임에 새로 계산).
// 가구 상자가 붙어 있으면(책상 · 의자) 치수 라벨이 겹쳐 읽을 수 없던 문제 (실서버 시험 매물, 11.19)
const _lv = new THREE.Vector3();
function declutterLabels() {
  if (!overlayOn) return;
  const hw = innerWidth / 2, hh = innerHeight / 2, items = [];
  overlay.traverseVisible((o) => {
    if (!o.isCSS2DObject) return;
    const el = o.element;
    if (el.style.display === 'none' || !el.parentNode) return;
    _lv.setFromMatrixPosition(o.matrixWorld).project(camera);
    if (_lv.z < -1 || _lv.z > 1) return;
    if (!el._lw) { el._lw = el.offsetWidth; el._lh = el.offsetHeight; }   // 글자는 바뀌지 않으므로 한 번만 잰다
    if (!el._lw) return;
    items.push({ el, x: _lv.x * hw + hw, y: -_lv.y * hh + hh, w: el._lw, h: el._lh, z: _lv.z });
  });
  if (items.length < 2) return;
  items.sort((a, b) => a.z - b.z);                    // 가까운 라벨이 제자리
  const placed = [];
  for (const it of items) {
    const left = it.x - it.w / 2, right = it.x + it.w / 2;
    let top = it.y - it.h / 2;
    for (let pass = 0; pass < 8; pass++) {
      const hit = placed.find((p) => left < p.right && right > p.left && top < p.bottom && top + it.h > p.top);
      if (!hit) break;
      top = hit.bottom + 2;
    }
    const dy = top - (it.y - it.h / 2);
    if (dy > 0.5) it.el.style.transform += ` translateY(${dy.toFixed(1)}px)`;
    placed.push({ left, right, top, bottom: top + it.h });
  }
}

renderer.setAnimationLoop((now) => {
  updatePointSize();
  if (room) {
    if (mode !== 'walk') { controls.update(); keepOrbitInRoom(); updateCutaway(); }
    else {
      walkUpdate(now);
      camera.position.copy(walk.pos);
      camera.rotation.set(walk.pitch, walk.yaw, 0, 'YXZ');   // 롤은 늘 0
    }
  }
  updateCeilingCut();
  updatePixelRatio(now);
  renderer.render(scene, camera);
  labels.render(scene, camera);
  declutterLabels();
});

window.DV = {
  loadScene, setMode, resetView, setOverlay, setObjectOwnership, setRemovedObjects, setEyeHeight, setWalkOptions,
  // 시험용: 1인칭 상태 · 격자
  walkInfo: () => ({ mode, pos: { x: walk.pos.x, y: walk.pos.y, z: walk.pos.z }, yaw: walk.yaw, pitch: walk.pitch, fov: camera.fov,
                     eye: fp.eye, eyeTarget: fp.eyeTarget, foot: fp.foot, target: fp.target, scheme: fp.scheme,
                     stick: !!fp.stick, wallDist: gridDist(walk.pos.x, walk.pos.z), pixelRatio: renderer.getPixelRatio(), scanBoxes,
                     grid: walkGrid && { nx: walkGrid.nx, nz: walkGrid.nz, cell: walkGrid.C, tris: walkGrid.tris, ms: walkGrid.ms,
                                         walls: walkGrid.wall.reduce((a, v) => a + v, 0) } }),
  debugInfo: () => {
    const root = scan?.root;
    const frames = Object.fromEntries([...objectModels].map(([id, m]) => [id, m.frame]));
    const gpu = { maxTextureSize: maxTextureSize(), pixelRatio: renderer.getPixelRatio() };
    if (!root) return { scan: null, frames, gpu };
    if (root.isPoints) {
      const m = root.userData.mask;
      return { scan: 'points', points: root.geometry.getAttribute('position').count, drawn: root.geometry.drawRange.count,
               footprint: root.userData.footprint, size: root.material.size, hidden: m?.hidden ?? 0,
               owned: m ? m.owner.reduce((a, v) => a + (v >= 0 ? 1 : 0), 0) : 0, maskMs: root.userData.maskMs, frames, gpu };
    }
    let tris = 0, owned = 0, hidden = 0;
    const textures = [];
    root.traverse((c) => {
      if (!c.isMesh) return;
      const g = c.geometry, mk = c.userData.mask;
      tris += Math.floor((g.index ? g.index.count : g.getAttribute('position').count) / 3);
      if (mk) { owned += mk.ownedOwner.length; hidden += mk.hidden; }
      for (const m of [].concat(c.material)) {
        const t = m?.map;
        if (t && !textures.some((x) => x.uuid === t.uuid)) {
          textures.push({ uuid: t.uuid, compressed: !!t.isCompressedTexture, width: t.image?.width, height: t.image?.height,
                          mips: t.mipmaps?.length ?? 0 });
        }
      }
    });
    return { scan: 'mesh', tris, owned, hidden, maskMs: root.userData.maskMs, frames, gpu, mirrors: mirrors.length,
             textures: textures.map(({ uuid, ...rest }) => rest) };
  },
  addFurniture, setFurnitureState, setFurnitureTransform, removeFurniture, select, objectShots,
};
post({ type: 'ready' });
