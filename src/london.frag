#version 330
in vec2 mapPosition;
in vec4 tint;
out vec4 finalColor;

void main() {
    // The London extract spans 7.2 x 5 km. Fade the last few blocks
    // independently along each axis so the corners taper too.
    vec2 inset = vec2(36.0, 25.0) - abs(mapPosition);
    vec2 weight = smoothstep(vec2(0.0), vec2(9.0, 7.0), inset);
    vec3 background = vec3(16.0, 27.0, 42.0) / 255.0;
    finalColor = vec4(mix(background, tint.rgb, weight.x * weight.y), 1.0);
}
