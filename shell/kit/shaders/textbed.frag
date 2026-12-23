#version 440
// The text bed of PageArtwork (04 §5.16, RUY-2151): one colour whose alpha is the product of two straight ramps, whole at
// the left and the bottom, clear at the right and the top. A gradient has one direction, so the product needs a shader; it
// reads no texture. Compiled to textbed.frag.qsb by qt_add_shaders (shell/kit/CMakeLists.txt).

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    float solidX;       // whole from the left edge to here, a share of the width; clear at the right edge
    float solidY;       // clear at the top edge, whole from here down, a share of the height
    vec4 color;         // premultiplied, as Qt passes it
};

void main()
{
    float h = clamp((1.0 - qt_TexCoord0.x) / max(1.0 - solidX, 0.0001), 0.0, 1.0);
    float v = clamp(qt_TexCoord0.y / max(solidY, 0.0001), 0.0, 1.0);
    fragColor = color * (h * v * qt_Opacity);
}
