"""London simulation polygons, in local metres. See docs/restrictions.md."""
import math


def pt(n, w):
    # Coordinates omit the common 51° N and 000° W prefixes.
    return (round((0.11 - (w // 100 * 60 + w % 100) / 3600) * 69400),
            round((0.51 - (n // 100 * 60 + n % 100) / 3600) * 111200))


def arc(a, center, b, nm=0.55):
    # Approximate clockwise arcs with tangent intersections, keeping SI endpoints.
    def angle(point):
        return math.atan2(point[1] - center[1], point[0] - center[0])
    start = angle(a)
    sweep = (angle(b) - start) % math.tau
    steps = math.ceil(sweep / math.radians(40))
    step = sweep / steps
    radius = nm * 1852 / math.cos(step / 2)
    for i in range(steps):
        theta = start + (i + 0.5) * step
        yield (round(center[0] + radius * math.cos(theta)),
               round(center[1] + radius * math.sin(theta)))


hyde = [
    pt(3212, 911), pt(3020, 648),
    *arc(pt(3020, 648), pt(3000, 730), pt(3001, 637)),
    pt(3001, 637), pt(2917, 634),
    *arc(pt(2917, 634), pt(2915, 726), pt(2852, 649)),
    pt(2852, 649), pt(2834, 719),
    *arc(pt(2834, 719), pt(2857, 756), pt(2858, 849)),
    pt(2858, 849), pt(2921, 847), pt(2939, 1132),
    *arc(pt(2939, 1132), pt(3011, 1123), pt(3028, 1209)),
    pt(3028, 1209), pt(3208, 1038),
    *arc(pt(3208, 1038), pt(3151, 952), pt(3212, 911)),
]
city = [pt(3125, 547), pt(3118, 439), pt(3043, 418), pt(3016, 433),
        pt(3037, 704), pt(3108, 653)]
dogs = [
    pt(3035, 25), pt(2954, 33), pt(2938, 22),
    *arc(pt(2938, 22), pt(2931, 49), pt(2921, 113), 0.3),
    pt(2921, 113), pt(3000, 154),
    *arc(pt(3000, 154), pt(3018, 110), pt(3035, 25)),
]
zones = [hyde, city, dogs]

# Prisons under SI 2023/1101. Brixton and Wandsworth are just south of the map.
pentonville = [pt(3256, 726), pt(3258, 659), pt(3257, 641), pt(3231, 624), pt(3222, 721)]
brixton = [pt(2722, 738), pt(2718, 710), pt(2709, 703), pt(2656, 707),
           pt(2650, 721), pt(2653, 755), pt(2714, 758)]
wandsworth = [pt(2722, 1030), pt(2653, 1006), pt(2636, 1042), pt(2659, 1111), pt(2714, 1056)]


def airport(x, z):
    # Approximate 2 NM disks using rounded centres and circumscribed polygons.
    radius = 3704 / math.cos(math.pi / 16)
    return [(round(x + radius * math.cos(i * math.pi / 8)),
             round(z + radius * math.sin(i * math.pi / 8))) for i in range(16)]


zones += [pentonville, brixton, wandsworth, airport(11500, 500), airport(-4800, 4450),
          [(5750, -300), (8500, -220), (8500, 830), (5750, 730)]]
names = ["Hyde Park", "City of London", "Isle of Dogs", "Pentonville", "Brixton",
         "Wandsworth", "London City", "London Heliport", "London City approach"]

# Fictional closures. Stops must remain reachable while both are active.
exercises = [(3150, -3600, 3550, -3200), (2710, 3110, 3390, 3790)]


def in_exercise(x, z):
    return any(left <= x <= right and top <= z <= bottom for left, top, right, bottom in exercises)


if __name__ == "__main__":
    print("pub const zones = [_][]const Point{")
    for name, polygon in zip(names, zones):
        print("    //", name)
        print("    &.{ " + ", ".join(f"p({x}, {z})" for x, z in polygon) + " },")
    print("};")
    print("\npub const exercises = [_][]const Point{")
    for left, top, right, bottom in exercises:
        print(f"    &.{{ p({left}, {top}), p({right}, {top}), p({right}, {bottom}), p({left}, {bottom}) }},")
    print("};")
