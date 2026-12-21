#version 330
in vec3 mapPosition;
in vec4 tint;
out vec4 finalColor;

void main() {
    // Horizontal units are 100 m in the local east/south plane.
    vec2 inset = vec2(90.0, 55.0) - abs(mapPosition.xz - vec2(20.0, 0.0));
    vec2 weight = smoothstep(vec2(0.0), vec2(14.0, 10.0), inset);
    vec3 background = vec3(16.0, 27.0, 42.0) / 255.0;
    vec3 surface = tint.rgb;
    vec3 normal = normalize(cross(dFdx(mapPosition), dFdy(mapPosition)));
    if (abs(normal.y) < 0.1) {
        // Shade vertical facades by orientation. The subtle storey bands
        // are illustrative and fade before they become subpixel.
        float sun = dot(normal, normalize(vec3(-0.4, 0.7, 0.6)));
        float floorIndex = mapPosition.y * 100.0 / 3.3;
        float detail = 1.0 - smoothstep(0.12, 0.4, fwidth(floorIndex));
        float band = smoothstep(0.26, 0.37, fract(floorIndex))
                   * (1.0 - smoothstep(0.76, 0.89, fract(floorIndex)));
        surface *= 1.05 + 0.52 * sun + 0.23 * detail * band;
    }
    finalColor = vec4(mix(background, surface, weight.x * weight.y), 1.0);
}
