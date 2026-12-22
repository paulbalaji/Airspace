#version 330
in vec3 mapPosition;
uniform vec2 mapHalfExtent;
flat in int material;
uniform float metresPerPixel;
out vec4 finalColor;

// Work in display colours until the final blend with the map edge.
const vec3 palette[15] = vec3[15](
    vec3(27, 120, 136),    // Thames
    vec3(60, 112, 100),    // park
    vec3(117, 95, 127),    // street
    vec3(255, 200, 145),   // bridge
    vec3(165, 135, 182),   // high roof
    vec3(78, 72, 114),     // low roofs
    vec3(89, 80, 125),
    vec3(75, 66, 108),
    vec3(58, 48, 99),      // facades
    vec3(46, 43, 86),
    vec3(148, 102, 128),   // rail
    vec3(211, 138, 138),   // arterial
    vec3(181, 130, 150),   // platform
    vec3(40, 83, 85),      // woodland
    vec3(232, 170, 174)    // tower
);

void main() {
    vec2 inset = mapHalfExtent - abs(mapPosition.xz - vec2(20.0, 0.0));
    vec2 weight = smoothstep(vec2(0.0), vec2(14.0, 10.0), inset);
    vec3 surface = palette[material];
    // A typical block spans several pixels at street scale and one or two
    // at Metro scale. Keep the transition independent of supersampling.
    float overview = smoothstep(2.0, 16.0, metresPerPixel);
    // Derivatives must be evaluated before the material branches.
    vec3 dx = dFdx(mapPosition), dy = dFdy(mapPosition);
    if (material == 8 || material == 9) {
        vec3 normal = normalize(cross(dx, dy));
        float sun = max(0.0, dot(normal.xz, vec2(-0.84, 0.54)));
        float height = smoothstep(0.0, 0.8, mapPosition.y);
        surface += vec3(35, 23, 42) * height + vec3(91, 42, 27) * sun * sun;

        // Fade storey detail before individual windows alias.
        const float floors = 100.0 / 3.3;
        float detail = 1.0 - smoothstep(0.12, 0.4, (abs(dx.y) + abs(dy.y)) * floors);
        float band = abs(fract(mapPosition.y * floors) - 0.54);
        surface += vec3(29, 23, 35) * detail * (1.0 - smoothstep(0.19, 0.32, band));
        // Preserve more sunlight high up on towers than on low walls.
        surface = mix(surface, vec3(48, 42, 77), overview * (0.82 - 0.47 * height));
    } else if (material >= 5 && material <= 7) {
        surface = mix(surface, vec3(54, 49, 88), overview * 0.84);
    } else if (material == 2 || material == 10) {
        // Local roads and rail recede first. Main roads and bridges stay legible.
        surface = mix(surface, vec3(73, 61, 96), smoothstep(1.5, 12.0, metresPerPixel));
    } else if (material == 0) {
        // A broad, map-anchored reflection across the central bends.
        float glint = abs(mapPosition.x + mapPosition.z * 0.6 - 18.0);
        surface += vec3(25, 30, 22) * (1.0 - smoothstep(0.0, 43.0, glint));
    }
    finalColor = vec4(mix(vec3(21, 21, 43), surface, weight.x * weight.y) / 255.0, 1.0);
}
