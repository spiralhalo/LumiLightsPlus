#include lumi:shaders/pass/header.glsl

/******************************************************
  lumi:shaders/pass/depth.frag
******************************************************/

uniform sampler2D u_vanilla_depth;

out float viewZ;

void main()
{
	float depth = texture(u_vanilla_depth, v_texcoord).r;
	vec4 temp = frx_inverseProjectionMatrix * vec4(viewportCoordinatesToNDCCoordinates(v_texcoord, depth), 1.0);
	viewZ = -temp.z / temp.w;
}
