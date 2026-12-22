#version 330
in vec3 mapPosition;
in vec4 tint;
out vec4 finalColor;

void main() {
    // Fade at the simulated boundary even where London scenery extends beyond it.
    vec2 inset = vec2(90.0, 55.0) - abs(mapPosition.xz - vec2(20.0, 0.0));
    vec2 weight = smoothstep(vec2(0.0), vec2(14.0, 10.0), inset);
    finalColor = vec4(tint.rgb, tint.a * weight.x * weight.y);
}
