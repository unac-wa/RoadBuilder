"""Branch and foliage generators for the two near levels, in Blender metres."""
from math import cos, sin, tau, pi, hypot
from random import Random
from mathutils import Vector


_Z = Vector((0, 0, 1))
_WOOD = (0.39, 0.28, 0.17)
_PINE = (0.26, 0.45, 0.26)
_LEAF = (0.42, 0.58, 0.21)


def _ray(angle):
    return Vector((cos(angle), sin(angle), 0.0))


def _shade(rgb, light):
    return tuple(c * light for c in rgb)


def evergreen(m, level):
    """A single leader, ten alternating whorls and drooping secondary shoots."""
    near = level == 0
    m.limb(_Z * 0.0, _Z * 4.25, 0.127, 0.009, 11 if near else 6, _WOOD)
    for tier, count in enumerate((9, 9, 8, 8, 7, 7, 6, 6, 5, 5)):
        t = tier / 9
        for index in range(count):
            # Each scaffold is independent of how many sprays the previous one had.
            rng = Random(7719 + 17 * tier + index)
            angle = tier * 2.40 + tau * index / count + rng.uniform(-0.14, 0.14)
            out = _ray(angle)
            side = _Z.cross(out)
            reach = (0.74 - 0.19*t - 0.36*t*t) * rng.uniform(0.88, 1.02)
            root = _Z * (1.64 + 2.39*t + rng.uniform(-0.07, 0.07))
            rise = -0.095 + 0.28*t + rng.uniform(-0.065, 0.065)
            end = root + out * reach + _Z * rise
            elbow = root.lerp(end, 0.56) - _Z * (0.11 * reach)
            elbow += side * rng.uniform(-0.055, 0.055)
            girth = 0.012 + 0.019 * reach
            if near:
                m.limb(root, elbow, girth, girth * 0.62, 4, _WOOD)
                m.limb(elbow, elbow.lerp(end, 0.81), girth * 0.62, 0.004, 3, _WOOD)
            else:
                m.limb(root, end.lerp(root, 0.15), girth, 0.004, 3, _WOOD)
            light = 0.84 + 0.21*t + rng.uniform(-0.075, 0.075)
            width = 0.17 + reach * (0.31 if near else 0.40)
            # Crossed main fronds read both from the sidewalk and from above.
            for roll in (0, pi / 2):
                m.card(root.lerp(elbow, 0.23), end, width, roll + rng.uniform(-0.22, 0.22),
                       _shade(_PINE, light), 'pine')
            for j in range(4 if near else 2):
                u = (j + 0.42) / (4 if near else 2)
                for sign in (-1, 1):
                    f = 0.16 + 0.65*u + rng.uniform(-0.04, 0.04)
                    if not near:
                        start = root.lerp(end, f)
                    elif f < 0.56:
                        start = root.lerp(elbow, f / 0.56)
                    else:
                        start = elbow.lerp(end, (f - 0.56) / 0.44)
                    spread = width * (0.81 - 0.48*u) * rng.uniform(0.78, 1.09)
                    tip = start + side * (sign * spread) + out * (reach * (0.42 - 0.24*u))
                    tip.z += rng.uniform(-0.14, 0.07) + t * 0.07
                    tint = _shade(_PINE, light + rng.uniform(-0.08, 0.13))
                    roll = sign * rng.uniform(0.12, 0.85)
                    m.card(start, tip, width * (0.51 if near else 0.78), roll, tint, 'pine')
                    if near:
                        spur = tip.lerp(end, 0.18) + _Z * rng.uniform(0.055, 0.145)
                        m.card(start, spur, width * 0.43, roll - sign * 1.34,
                               _shade(tint, 1.07), 'pine')
    for i in range(5):
        angle = i * 2.4
        tip = _ray(angle) * (0.018 * i) + _Z * (4.40 - i * 0.022)
        m.card(_Z * 3.98, tip, 0.21, angle, _shade(_PINE, 1.09), 'pine')


def shrub(m, level):
    """Multiple stems with lower spreading fans and a taller irregular centre."""
    near = level == 0
    for i in range(14):
        outer = i < 9
        rng = Random(22817 + i)
        angle = i * 2.399963 + rng.uniform(-0.10, 0.10)
        out = _ray(angle)
        side = _Z.cross(out)
        root = out * rng.uniform(0.015, 0.065)
        reach = rng.uniform(0.30, 0.365) if outer else rng.uniform(0.08, 0.17)
        height = rng.uniform(0.55, 0.78) if outer else rng.uniform(0.86, 0.99)
        stem = out * reach + _Z * height
        elbow = root.lerp(stem, 0.42) + out * (0.26 * reach) + side * rng.uniform(-0.045, 0.045)
        m.limb(root, elbow, 0.022, 0.014, 4 if near else 3, _WOOD)
        m.limb(elbow, stem, 0.014, 0.005, 4 if near else 3, _WOOD)
        # Keep every other twig in the middle distance, including both ends.
        for j in range(0, 7, 1 if near else 2):
            rng = Random(93107 + 19 * i + j)
            u = 0.16 + 0.84 * j / 6
            start = root.lerp(elbow, u / 0.42) if u < 0.42 else elbow.lerp(stem, (u - 0.42) / 0.58)
            axis = _ray(angle + rng.uniform(0.44, 1.28) * (-1 if j % 2 else 1))
            center = start + axis * rng.uniform(0.075, 0.131) + _Z * rng.uniform(0.035, 0.078)
            m.limb(start, center, 0.009, 0.003, 3, _WOOD)
            light = 0.84 + 0.25 * center.z + rng.uniform(-0.065, 0.065)
            for k in range(16 if near else 6):
                # A fan of off-axis leafy stems. Darker undersides fill the gaps.
                heading = angle + k * 2.399963 + rng.uniform(-0.21, 0.21)
                reach = rng.uniform(0.09, 0.19) * (1.0 if near else 1.18)
                tip = center + _ray(heading) * reach + out * 0.058
                tip.z += rng.uniform(-0.085, 0.184) + u * 0.047
                tip.z = max(0.088, min(tip.z, 1.16 + rng.uniform(-0.022, 0.013)))
                radius = hypot(tip.x, tip.y)
                if radius > 0.518:
                    tip.x *= 0.518 / radius
                    tip.y *= 0.518 / radius
                width = rng.uniform(0.098, 0.146) * (1.0 if near else 1.48)
                base = start.lerp(center, rng.uniform(0.41, 0.99))
                tint = _shade(_LEAF, light + rng.uniform(-0.079, 0.09))
                m.card(base, tip, width, rng.uniform(-1.45, 1.45), tint, 'leaf')
