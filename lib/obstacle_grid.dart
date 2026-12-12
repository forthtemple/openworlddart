// Obstacles: the MudClient3D way of stopping you walking through things.
//
// Terrain meshes with "obstacle" in their name (as in the Android games'
// <SPACE obstacle="obstacle">) mark ground you can't stand on. They're
// treated as flat 2D shapes on the x/z plane: if the point you'd move to is
// inside any obstacle triangle, seen from above, it's blocked, whatever the
// triangle's height or which way it faces (MS3DModel.getCollision).
//
// This complements Space.distanceWall: a wall stops you when a ray in the
// direction you're moving hits it; an obstacle stops you when you'd be
// standing on top of (or under) it. Obstacles suit flat footprints drawn
// on the ground plan (a building's floor area, a fountain, a fenced lawn),
// and they can't be slipped through at a corner or with a big step.
//
// Triangles are bucketed into a uniform x/z grid once (obstacles don't
// move), so a query only tests the few triangles in one cell.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:three_js/three_js.dart' as THREE;

class ObstacleGrid {
  // x/z of each triangle's three corners: ax, az, bx, bz, cx, cz.
  late Float64List _tris;
  late Int32List _cellStart; // triangles of cell k: _cellTris[_cellStart[k] .. _cellStart[k+1]-1]
  late Int32List _cellTris;
  double _minX = 0, _minZ = 0, _cellSize = 1;
  int _nx = 0, _nz = 0;
  int triangleCount = 0;
  bool get isEmpty => triangleCount == 0;

  /// Meshes found (for hiding them, debugging).
  final List<THREE.Mesh> meshes = [];

  static const int _maxCells = 1000000;

  /// [objects] are the obstacle objects; any Mesh under them counts.
  /// Their matrixWorld must be up to date.
  ObstacleGrid.build(List<THREE.Object3D> objects) {
    final a = THREE.Vector3(), b = THREE.Vector3(), c = THREE.Vector3();
    final tris = <double>[];
    for (final o in objects) {
      o.traverse((obj) {
        if (obj is! THREE.Mesh) return;
        final geometry = obj.geometry;
        final position = geometry?.attributes['position'];
        if (geometry == null || position == null) return;
        meshes.add(obj);
        final matrix = obj.matrixWorld;
        final index = geometry.index;
        final int n = index != null ? index.count : position.count as int;
        for (int j = 0; j + 2 < n; j += 3) {
          final ia = index != null ? index.getX(j)!.toInt() : j;
          final ib = index != null ? index.getX(j + 1)!.toInt() : j + 1;
          final ic = index != null ? index.getX(j + 2)!.toInt() : j + 2;
          a.fromBuffer(position, ia).applyMatrix4(matrix);
          b.fromBuffer(position, ib).applyMatrix4(matrix);
          c.fromBuffer(position, ic).applyMatrix4(matrix);
          // Area on the x/z plane; vertical triangles have none and can't
          // contain a point seen from above.
          final area = (b.x - a.x) * (c.z - a.z) - (c.x - a.x) * (b.z - a.z);
          if (area.abs() < 1e-12) continue;
          tris
            ..add(a.x.toDouble())
            ..add(a.z.toDouble())
            ..add(b.x.toDouble())
            ..add(b.z.toDouble())
            ..add(c.x.toDouble())
            ..add(c.z.toDouble());
        }
      });
    }
    _index(Float64List.fromList(tris));
  }

  /// From x/z triangle corners already in world space:
  /// ax, az, bx, bz, cx, cz for each triangle.
  ObstacleGrid.fromTriangles(Float64List tris) {
    _index(tris);
  }

  void _index(Float64List tris) {
    _tris = tris;
    triangleCount = tris.length ~/ 6;
    if (triangleCount == 0) {
      _cellStart = Int32List(1);
      _cellTris = Int32List(0);
      return;
    }

    // Grid bounds and a cell size of about the average triangle size.
    var minX = double.infinity, maxX = -double.infinity, minZ = double.infinity, maxZ = -double.infinity;
    var sumExtent = 0.0;
    for (int t = 0; t < triangleCount; t++) {
      final x0 = math.min(_tris[t * 6], math.min(_tris[t * 6 + 2], _tris[t * 6 + 4]));
      final x1 = math.max(_tris[t * 6], math.max(_tris[t * 6 + 2], _tris[t * 6 + 4]));
      final z0 = math.min(_tris[t * 6 + 1], math.min(_tris[t * 6 + 3], _tris[t * 6 + 5]));
      final z1 = math.max(_tris[t * 6 + 1], math.max(_tris[t * 6 + 3], _tris[t * 6 + 5]));
      minX = math.min(minX, x0);
      maxX = math.max(maxX, x1);
      minZ = math.min(minZ, z0);
      maxZ = math.max(maxZ, z1);
      sumExtent += math.max(x1 - x0, z1 - z0);
    }
    var cell = math.max(sumExtent / triangleCount, 1e-6);
    while (((maxX - minX) / cell + 1) * ((maxZ - minZ) / cell + 1) > _maxCells) {
      cell *= 2;
    }
    _minX = minX;
    _minZ = minZ;
    _cellSize = cell;
    _nx = ((maxX - minX) / cell).floor() + 1;
    _nz = ((maxZ - minZ) / cell).floor() + 1;

    // Two passes: count per cell, then fill.
    final counts = Int32List(_nx * _nz + 1);
    void eachCell(int t, void Function(int k) f) {
      final x0 = math.min(_tris[t * 6], math.min(_tris[t * 6 + 2], _tris[t * 6 + 4]));
      final x1 = math.max(_tris[t * 6], math.max(_tris[t * 6 + 2], _tris[t * 6 + 4]));
      final z0 = math.min(_tris[t * 6 + 1], math.min(_tris[t * 6 + 3], _tris[t * 6 + 5]));
      final z1 = math.max(_tris[t * 6 + 1], math.max(_tris[t * 6 + 3], _tris[t * 6 + 5]));
      final cx0 = ((x0 - _minX) / _cellSize).floor().clamp(0, _nx - 1);
      final cx1 = ((x1 - _minX) / _cellSize).floor().clamp(0, _nx - 1);
      final cz0 = ((z0 - _minZ) / _cellSize).floor().clamp(0, _nz - 1);
      final cz1 = ((z1 - _minZ) / _cellSize).floor().clamp(0, _nz - 1);
      for (int cz = cz0; cz <= cz1; cz++) {
        for (int cx = cx0; cx <= cx1; cx++) {
          f(cz * _nx + cx);
        }
      }
    }

    for (int t = 0; t < triangleCount; t++) {
      eachCell(t, (k) => counts[k + 1]++);
    }
    for (int k = 0; k < _nx * _nz; k++) {
      counts[k + 1] += counts[k];
    }
    _cellStart = counts;
    _cellTris = Int32List(counts[_nx * _nz]);
    final fill = Int32List.fromList(counts.sublist(0, _nx * _nz));
    for (int t = 0; t < triangleCount; t++) {
      eachCell(t, (k) => _cellTris[fill[k]++] = t);
    }
  }

  /// True if (x, z) in three.js world space is inside an obstacle triangle,
  /// seen from above. Points exactly on an edge count as inside.
  bool contains(double x, double z) {
    if (triangleCount == 0) return false;
    final cx = ((x - _minX) / _cellSize).floor();
    final cz = ((z - _minZ) / _cellSize).floor();
    if (cx < 0 || cz < 0 || cx >= _nx || cz >= _nz) return false;
    final k = cz * _nx + cx;
    for (int i = _cellStart[k]; i < _cellStart[k + 1]; i++) {
      final t = _cellTris[i] * 6;
      final ax = _tris[t], az = _tris[t + 1];
      final bx = _tris[t + 2], bz = _tris[t + 3];
      final qx = _tris[t + 4], qz = _tris[t + 5];
      final d1 = (bx - ax) * (z - az) - (x - ax) * (bz - az);
      final d2 = (qx - bx) * (z - bz) - (x - bx) * (qz - bz);
      final d3 = (ax - qx) * (z - qz) - (x - qx) * (az - qz);
      final hasNeg = d1 < 0 || d2 < 0 || d3 < 0;
      final hasPos = d1 > 0 || d2 > 0 || d3 > 0;
      if (!(hasNeg && hasPos)) return true;
    }
    return false;
  }
}
