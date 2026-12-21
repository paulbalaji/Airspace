#version 330
in vec3 vertexPosition;
in vec4 vertexColor;
uniform mat4 mvp;
out vec2 mapPosition;
out vec4 tint;

void main() {
    mapPosition = vertexPosition.xz;
    tint = vertexColor;
    gl_Position = mvp * vec4(vertexPosition, 1.0);
}
