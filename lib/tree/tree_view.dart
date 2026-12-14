import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

/// One tree made in Blender (blender_models/tree), standing on a lawn and
/// moving in the wind. Drag to orbit, scroll or pinch to zoom.
///
/// `?trees=N` in the page URL plants a grove of N trees instead, drawn with
/// instancing (one draw per tree part, whatever N is), to measure the cost.
class TreeView extends StatefulWidget {
  const TreeView({super.key});

  @override
  State<TreeView> createState() => _TreeViewState();
}

/// The tree's bark or leaves, drawn with the wind material. The model's own
/// textures are copied over once the GPU has them.
class _WindPart {
  _WindPart(this.material, this.source);

  final PreprocessedMaterial material;
  final PhysicallyBasedMaterial source;
  bool bound = false;

  /// Hands the model's textures to the wind material. Returns false while
  /// they are still being decoded.
  bool bind() {
    final color = source.baseColorTexture;
    final normal = source.normalTexture;
    final c = color?.sampledTexture;
    if (c == null || (normal != null && normal.sampledTexture == null)) {
      return false;
    }
    material.parameters.setTexture(
      'base_color_texture',
      c,
      sampler: color!.sampledSampler,
    );
    if (normal != null) {
      material.parameters.setTexture(
        'normal_texture',
        normal.sampledTexture!,
        sampler: normal.sampledSampler,
      );
    }
    return bound = true;
  }
}

class _TreeViewState extends State<TreeView> {
  final Scene _scene = Scene();
  final Node _cameraNode = Node(name: 'camera');
  final CameraComponent _camera = CameraComponent(
    projection: PerspectiveProjection(near: 0.1, far: 400),
  );
  late final OrbitCameraController _orbit;
  final List<_WindPart> _parts = [];
  final ValueNotifier<double> _wind = ValueNotifier(0.4);
  final ValueNotifier<String> _status = ValueNotifier('');
  double _time = 0;
  int _frames = 0;
  double _frameTime = 0;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    Scene.initializeStaticResources().then((_) => _build());
  }

  Future<void> _build() async {
    // Lighting: a warm afternoon sun with soft shadows over the default sky
    // lighting, ACES tone mapping and ambient occlusion under the crown.
    _scene.directionalLight = DirectionalLight(
      direction: vm.Vector3(-0.55, -1.0, -0.4),
      color: vm.Vector3(1.0, 0.95, 0.86),
      intensity: 4.0,
      castsShadow: true,
      shadowMaxDistance: 60,
      shadowCascadeCount: 2,
      shadowMapResolution: 2048,
      shadowSoftness: 0.15,
      shadowCasterFaces: ShadowCasterFaces.both,
    );
    _scene.environmentSettings = EnvironmentSettings(
      toneMapping: ToneMappingMode.aces,
      ambientOcclusionEnabled: true,
      ambientOcclusionMethod: AmbientOcclusionMethod.groundTruth,
      ambientOcclusionRadius: 1.5,
    );

    _scene.add(
      Node(
        name: 'lawn',
        mesh: Mesh(
          PlaneGeometry(width: 120, depth: 120),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.2, 0.32, 0.1, 1)
            ..roughnessFactor = 1
            ..metallicFactor = 0,
        ),
      ),
    );

    final tree = await Node.fromGlbAsset('models/tree.glb');
    for (final node in tree.meshNodes) {
      for (final primitive in node.mesh!.primitives) {
        final source = primitive.material;
        if (source is! PhysicallyBasedMaterial) continue;
        final leaf = source.alphaMode == AlphaMode.mask;
        final wind = await loadFmatMaterial('assets/tree/tree_wind.fmat');
        wind.parameters
          ..setFloat('leaf', leaf ? 1 : 0)
          ..setFloat('roughness', leaf ? 0.85 : 0.92);
        if (leaf) {
          // Leaf-shaped shadows instead of solid cards. The engine's own
          // PhysicallyBasedMaterial makes this call for masked materials; a
          // custom .fmat has no public route to it yet.
          // ignore: invalid_use_of_protected_member
          wind.configureDepthAlphaMask(texture: source.baseColorTexture);
        }
        final part = _WindPart(wind, source);
        part.bind();
        _parts.add(part);
        primitive.material = wind;
      }
    }
    final count = int.tryParse(Uri.base.queryParameters['trees'] ?? '') ?? 1;
    if (count <= 1) {
      _scene.add(tree);
    } else {
      _scene.add(_grove(tree, count));
    }

    _orbit = OrbitCameraController(
      target: vm.Vector3(0, count > 1 ? 2.5 : 3.2, 0),
      distance: count > 1 ? 26 + count * 0.9 : 15,
      azimuth: -0.7,
      polar: count > 1 ? 0.35 : 0.18,
      minDistance: 2,
      maxDistance: 120,
      minPolar: -0.1,
      maxPolar: 1.3,
      smoothing: 0.2,
    );

    _cameraNode
      ..addComponent(_camera)
      ..addComponent(_orbit);
    _scene.add(_cameraNode);
    if (mounted) setState(() => _ready = true);
  }

  /// [count] copies of [tree] scattered over a clearing, each with its own
  /// turn, size and wind timing. Every tree part becomes one instanced mesh.
  Node _grove(Node tree, int count) {
    final rnd = Random(7);
    final spots = <vm.Vector2>[];
    while (spots.length < count) {
      final r = 7.0 * sqrt(count.toDouble()) * sqrt(rnd.nextDouble());
      final a = rnd.nextDouble() * 2 * pi;
      final p = vm.Vector2(cos(a) * r, sin(a) * r);
      if (spots.every((q) => q.distanceTo(p) > 5.5)) spots.add(p);
    }
    final grove = Node(name: 'grove');
    for (final node in tree.meshNodes) {
      final local = node.globalTransform;
      for (final primitive in node.mesh!.primitives) {
        final mesh = InstancedMesh(
          geometry: primitive.geometry,
          material: primitive.material,
          cullInstances: true,
        );
        for (var i = 0; i < count; i++) {
          final place = vm.Matrix4.compose(
            vm.Vector3(spots[i].x, 0, spots[i].y),
            vm.Quaternion.axisAngle(vm.Vector3(0, 1, 0), i * 2.39996),
            vm.Vector3.all(0.85 + 0.3 * ((i * 0.618) % 1)),
          );
          mesh.addInstance(
            place * local,
            color: vm.Vector4((i * 0.618034) % 1, 1, 1, 1),
          );
        }
        grove.add(Node()..addComponent(InstancedMeshComponent(mesh)));
      }
    }
    return grove;
  }

  void _onTick(Duration elapsed, double dt) {
    _time += dt;
    for (final p in _parts) {
      if (!p.bound) p.bind();
      p.material.parameters
        ..setFloat('time', _time)
        ..setFloat('strength', _wind.value);
    }
    _frames++;
    _frameTime += dt;
    if (_frameTime >= 1) {
      _status.value = '${(_frames / _frameTime).round()} FPS';
      _frames = 0;
      _frameTime = 0;
    }
  }

  @override
  void dispose() {
    _wind.dispose();
    _status.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const ColoredBox(
        color: Color(0xffa9c8e6),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        // A plain sky behind the 3D view, which clears transparent.
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xff5d8fc9), Color(0xffbcd4ea)],
            ),
          ),
        ),
        CameraControls(
          controller: _orbit,
          child: SceneView(
            _scene,
            camera: _camera.toCamera(),
            onTick: _onTick,
          ),
        ),
        Positioned(
          left: 16,
          top: 16,
          child: ValueListenableBuilder(
            valueListenable: _status,
            builder: (_, s, _) => Text(
              s,
              style: const TextStyle(color: Colors.white, fontSize: 14),
            ),
          ),
        ),
        Positioned(
          left: 16,
          right: 16,
          bottom: 16,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black45,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(
                    children: [
                      const Icon(Icons.air, color: Colors.white),
                      const SizedBox(width: 8),
                      const Text('Wind', style: TextStyle(color: Colors.white)),
                      Expanded(
                        child: ValueListenableBuilder(
                          valueListenable: _wind,
                          builder: (_, v, _) => Slider(
                            value: v,
                            onChanged: (x) => _wind.value = x,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
