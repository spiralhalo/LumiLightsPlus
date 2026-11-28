#include lumi:shaders/lib/util.glsl

#include lumi:shaders/prog/clouds.glsl
#include lumi:shaders/prog/fog.glsl
#include lumi:shaders/prog/shading.glsl
#include lumi:shaders/prog/sky.glsl
#include lumi:shaders/prog/tonemap.glsl

/*******************************************************
 *  lumi:shaders/prog/reflection.glsl
 *******************************************************/

#if !defined(VERTEX_SHADER) && (defined(POST_SHADER) || defined(FORWARD_TRANSLUCENT))
const float HITBOX = 0.125;
const int MAXSTEPS = 30;
const int PERIOD = 2;
const int REFINE = 8;

void clipSides(inout vec3 end, in vec3 start)
{
	float delta, param = 1.0;

	if (end.z > 1.0) {
		delta = end.z - start.z;
		param = min(param, (1.0 - start.z) / delta);
	}

	if (end.y < 0.0) {
		delta = end.y - start.y;
		param = min(param, (0.0 - start.y) / delta);
	} else if (end.y > 1.0) {
		delta = end.y - start.y;
		param = min(param, (1.0 - start.y) / delta);
	}

	if (end.x < 0.0) {
		delta = end.x - start.x;
		param = min(param, (0.0 - start.x) / delta);
	} else if (end.x > 1.0) {
		delta = end.x - start.x;
		param = min(param, (1.0 - start.x) / delta);
	}

	end = start + (end - start) * param;
}

vec3 clipNear(vec3 end, vec3 start, float nearZ)
{
	if (!depthIsReversed) {
		if (end.z > nearZ) {
			float delta = end.z - start.z;
			float param = (nearZ - start.z) / delta;
			return start + (end - start) * clamp(param, 0.0, 1.0);
		}
	}
	else {
		if (end.z < nearZ) {
			float delta = start.z - end.z;
			float param = (start.z - nearZ) / delta;
			return start + (end - start) * (1.0 - clamp(param, 0.0, 1.0));
		}
	}

	return end;
}

vec3 reflectionMarch_v2(
	sampler2D depthBuffer,
	vec3 viewStartPos,
	vec3 viewMarch,
	float nearZ,
	vec2 screenCord
	// bool prevFrame
) {
	// padding to prevent back face reflection. we want the divisor to be as small as possible.
	// too small with cause distortion of reflection near the reflector
	float padding = -viewStartPos.z / 12.;
	viewStartPos = viewStartPos + viewMarch * padding;

	vec4 temp;
	// if (prevFrame)
	// 	temp = frx_lastProjectionMatrix * vec4(viewStartPos, 1.0);
	temp = frx_projectionMatrix * vec4(viewStartPos, 1.0);
	vec3 uvStartPos = clipCoordinatesToViewportCoordinates(temp);

	float maxTravel = frx_viewDistance;

	vec3 viewEndPos = viewStartPos + maxTravel * viewMarch;
	viewEndPos = clipNear(viewEndPos, viewStartPos, nearZ * 30.); // no question
	// if (prevFrame)
	// 	temp = frx_lastProjectionMatrix * vec4(viewEndPos, 1.0);
	temp = frx_projectionMatrix * vec4(viewEndPos, 1.0);
	vec3 uvEndPos = clipCoordinatesToViewportCoordinates(temp);

	clipSides(uvEndPos, uvStartPos);

	vec3 uvMarch = (uvEndPos - uvStartPos) / float(MAXSTEPS);
	vec3 uvRayPos = uvStartPos;

	// best thickness for reflecting extreme angles is 0.0064 // 0.0004 was the old option
	float thickness = mix(0.0016, 0.0064, abs(viewMarch.z));

	float marchSign = sign(uvMarch.z);
	float lastZ = uvStartPos.z;//texture(depthBuffer, screenCord).r;// - 0.0016 * marchSign;

	float sampledZ;
	float hit = 0.0;
	float dZ;
	int steps;

	for (steps=0; steps < MAXSTEPS && hit < 1.0; steps++) {
		uvRayPos = uvRayPos + uvMarch;
		sampledZ = texture(depthBuffer, uvRayPos.xy).r;
		dZ = !depthIsReversed ? uvRayPos.z - sampledZ : sampledZ - uvRayPos.z;

		bool edge = marchSign * (sampledZ - lastZ) > 0.0;
		// inwards reflections look especially wack without thickness limit
		bool doHit = dZ < thickness && dZ > 0;

		if (doHit && edge) {
			hit = 1.0;
		}
	}

	uvMarch *= -1.0 / float(REFINE);

	for (int i=0; i<REFINE && hit == 1.0; i++) {
		vec3 uvNextPos = uvRayPos + uvMarch;
		float nextZ = texture(depthBuffer, uvNextPos.xy).r;
		float nextdZ = uvNextPos.z - nextZ;

		if (nextdZ < 0 || abs(nextdZ) > abs(dZ)) break;

		dZ = nextdZ;
		sampledZ = nextZ;
		uvRayPos = uvNextPos;
	}

	return vec3(uvRayPos.xy, hit);
}

const float JITTER_STRENGTH = 0.6;

vec4 reflection(
	vec3 albedo,
	sampler2D colorBuffer,
	sampler2D depthBuffer,
	sampler2D natureTexture,
	sampler2DArray resources,
	vec3 rawMat,
	vec3 eyePos,
	vec3 vertexNormal,
	vec3 normal,
	vec4 light,
	vec2 screenCoord,
	vec2 screenSize,
	bool prevFrame
) {
	vec3 viewPos;
	// if (prevFrame)
	// 	eyePos += frx_cameraPos - frx_lastCameraPos;
	// 	viewPos = (frx_lastViewMatrix * vec4(eyePos, 1.0)).xyz;
	// 	normalMatrix = mat3(frx_lastViewMatrix);
	// 	vec4 temp = frx_lastProjectionMatrix * vec4(viewPos, 1.0);
	// 	screenCoord = (temp.xy / temp.w) * 0.5 + 0.5;
	viewPos = (frx_viewMatrix * vec4(eyePos, 1.0)).xyz;

	float roughness = rawMat.x;

	// TODO: rain puddles?

	vec3 jitterPrc;

	// view bobbing shaking reduction, thanks to fewizz
	vec3 nearNdc = viewportCoordinatesToNDCCoordinates(screenCoord, !depthIsReversed ? -1.0 : 2.0);
	vec4 nearPos;
	// if (prevFrame)
		// nearPos = inverse(frx_lastProjectionMatrix) * nearNdc;
	nearPos = frx_inverseProjectionMatrix * vec4(nearNdc, 1.0);
	nearPos.xyz /= nearPos.w;

	vec3 viewToEye  = normalize(-viewPos + nearPos.xyz);
	vec3 viewToFrag = -viewToEye;
	vec3 viewNormal = normalize(frx_normalModelMatrix * normal);
	vec3 viewMarch  = reflectRough(resources, viewToFrag, viewNormal, roughness, screenCoord, screenSize, jitterPrc);
	vec3 march = viewMarch * frx_normalModelMatrix;

	#ifdef VOLUMETRIC_CLOUDS
	vec3 cloudPos = march * frx_viewDistance * 4.0;
	#endif

	#ifdef SS_REFLECTION
	vec4 objLight = vec4(0.0);
	if (roughness <= REFLECTION_MAXIMUM_ROUGHNESS) {
		// Impossible Ray Resultion:
		vec3 viewVertexNormal = normalize(frx_normalModelMatrix * vertexNormal);
		bool impossibleRay	= dot(viewVertexNormal, viewMarch) < 0;

		if (impossibleRay)
		{
			normal = vertexNormal;
			viewNormal = viewVertexNormal;
			viewMarch = normalize(reflect(viewToFrag, viewNormal) + jitterPrc);
			march = viewMarch * frx_normalModelMatrix;
		}

		// reduce jagginess
		float startJitter = getRandomFloat(resources, screenCoord, screenSize) * mix(0.2, 1.0, roughness);
		vec3 viewStartPos = viewPos + viewMarch * startJitter;

		vec3 result = reflectionMarch_v2(depthBuffer, viewStartPos, viewMarch, nearPos.z, screenCoord);

		vec2 uvFade = smoothstep(0.5, 0.475 + l2_clampScale(0.1, 0.0, viewVertexNormal.z) * 0.024, abs(result.xy - 0.5));
		result.z *= min(uvFade.x, uvFade.y);

		vec3 reflectedNdc = viewportCoordinatesToNDCCoordinates(result.xy, texture(depthBuffer, result.xy).r);
		vec4 reflectedPos;
		// if (prevFrame)
			// reflectedPos = inverse(frx_lastViewProjectionMatrix) * reflectedNdc;
		reflectedPos = frx_inverseViewProjectionMatrix * vec4(reflectedNdc, 1.0);
		 
		reflectedPos.xyz /= reflectedPos.w;
		float dist = length(reflectedPos.xyz);
		float distanceFade = fogFactor(dist, march, frx_cameraInFluid == 1);
		float edgeBlendFade = edgeBlendFactor(dist);

		
		#ifdef VOLUMETRIC_CLOUDS
		cloudPos = reflectedPos.xyz;
		#endif

		result.z *= 1.0 - pow(distanceFade, 3.0);
		result.z *= 1.0 - edgeBlendFade;

		vec4 reflectedColor;
		vec2 reflectedUV;
		if (prevFrame)
		{
			vec4 reprojectedPos = (
				frx_lastViewProjectionMatrix
				* vec4(reflectedPos.xyz + frx_cameraPos - frx_lastCameraPos, 1.0)
			);
			reprojectedPos.xy /= reprojectedPos.w;
			reflectedUV = reprojectedPos.xy * 0.5 + 0.5;
		}
		else
		{
			reflectedUV = result.xy;
		}

		reflectedColor = texture(colorBuffer, reflectedUV);

		objLight = vec4(reflectedColor.rgb, result.z);
	}
	#else
	const vec4 objLight = vec4(0.0);
	#endif

	vec3 skyLight = skyRadiance(resources, rawMat.xy, march, light.yw) * skyReflectionFac(march);
	vec3 envLight = blockLightColor(light.x, light.z) * lightmapRemap(light.x) * (1.0 - frx_smoothedEyeBrightness.y);
	vec3 baseReflection = envLight + mix(skyLight, objLight.rgb, objLight.a);

	#ifdef VOLUMETRIC_CLOUDS
	vec4 clouds = customClouds(
		natureTexture,
		natureTexture,
		resources,
		texture(depthBuffer, screenCoord).r,
		screenCoord,
		screenSize,
		cloudPos,
		march,
		NUM_SAMPLE / 2,
		vec4(skyLight, 1.0));
	baseReflection = mix(baseReflection, clouds.rgb, clouds.a * float(frx_worldIsOverworld));
	#endif

	vec3 reflectedLight = reflectionPbr(albedo, rawMat.xy, baseReflection, viewMarch, viewToEye);

	return vec4(reflectedLight, 0.0);
}
#endif