#version 330
in vec3 vertexPosition;
in vec4 vertexColor;
uniform mat4 mvp;
out vec3 mapPosition;
out vec4 tint;

void main() {
    mapPosition = vertexPosition;
    tint = vertexColor;
    gl_Position = mvp * vec4(vertexPosition, 1.0);
}
