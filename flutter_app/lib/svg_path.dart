
import 'package:flutter/material.dart';

final RegExp _svgTokenRe = RegExp(
  r'[MmLlHhVvCcSsAaZz]|[+-]?(?:\d+\.\d*|\.\d+|\d+)(?:[eE][+-]?\d+)?',
);

/// Parses standard SVG path data (`M/m`, `L/l`, `H/h`, `V/v`, `C/c`, `S/s`, `A/a`, `Z/z`)
/// into a Flutter [Path] in the path's native viewBox coordinate system.
Path parseSvgPathData(String d) {
  final tokens = _svgTokenRe.allMatches(d).map((m) => m.group(0)!).toList();
  final path = Path();
  var i = 0;
  var cmd = '';
  var prevCmd = '';
  var cx = 0.0, cy = 0.0;
  var sx = 0.0, sy = 0.0;
  var prevCtrlX = 0.0, prevCtrlY = 0.0;

  bool isCommandToken(String t) {
    final c = t.codeUnitAt(0);
    return (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
  }

  double nextNum() => double.parse(tokens[i++]);

  while (i < tokens.length) {
    if (isCommandToken(tokens[i])) {
      cmd = tokens[i++];
    }
    final isRel = cmd.codeUnitAt(0) >= 97;
    switch (cmd) {
      case 'M':
      case 'm':
        final x = nextNum();
        final y = nextNum();
        cx = isRel ? cx + x : x;
        cy = isRel ? cy + y : y;
        sx = cx;
        sy = cy;
        path.moveTo(cx, cy);
        prevCmd = 'M';
        cmd = isRel ? 'l' : 'L';
      case 'L':
      case 'l':
        final x = nextNum();
        final y = nextNum();
        cx = isRel ? cx + x : x;
        cy = isRel ? cy + y : y;
        path.lineTo(cx, cy);
        prevCmd = 'L';
      case 'H':
      case 'h':
        final x = nextNum();
        cx = isRel ? cx + x : x;
        path.lineTo(cx, cy);
        prevCmd = 'H';
      case 'V':
      case 'v':
        final y = nextNum();
        cy = isRel ? cy + y : y;
        path.lineTo(cx, cy);
        prevCmd = 'V';
      case 'C':
      case 'c':
        var x1 = nextNum();
        var y1 = nextNum();
        var x2 = nextNum();
        var y2 = nextNum();
        var x = nextNum();
        var y = nextNum();
        if (isRel) {
          x1 += cx;
          y1 += cy;
          x2 += cx;
          y2 += cy;
          x += cx;
          y += cy;
        }
        path.cubicTo(x1, y1, x2, y2, x, y);
        prevCtrlX = x2;
        prevCtrlY = y2;
        cx = x;
        cy = y;
        prevCmd = 'C';
      case 'S':
      case 's':
        final x1 = (prevCmd == 'C' || prevCmd == 'S') ? (2 * cx - prevCtrlX) : cx;
        final y1 = (prevCmd == 'C' || prevCmd == 'S') ? (2 * cy - prevCtrlY) : cy;
        var x2 = nextNum();
        var y2 = nextNum();
        var x = nextNum();
        var y = nextNum();
        if (isRel) {
          x2 += cx;
          y2 += cy;
          x += cx;
          y += cy;
        }
        path.cubicTo(x1, y1, x2, y2, x, y);
        prevCtrlX = x2;
        prevCtrlY = y2;
        cx = x;
        cy = y;
        prevCmd = 'S';
      case 'A':
      case 'a':
        final rx = nextNum().abs();
        final ry = nextNum().abs();
        final xAxisRot = nextNum();
        final largeArc = nextNum() != 0.0;
        final sweep = nextNum() != 0.0;
        var x = nextNum();
        var y = nextNum();
        if (isRel) {
          x += cx;
          y += cy;
        }
        path.arcToPoint(
          Offset(x, y),
          radius: Radius.elliptical(rx, ry),
          rotation: xAxisRot,
          largeArc: largeArc,
          clockwise: sweep,
        );
        cx = x;
        cy = y;
        prevCmd = 'A';
      case 'Z':
      case 'z':
        path.close();
        cx = sx;
        cy = sy;
        prevCmd = 'Z';
        if (i < tokens.length && !isCommandToken(tokens[i])) {
          cmd = 'M';
        }
      default:
        i++;
    }
  }
  return path;
}
