/*
 * C compile of transform-property-batch-gate.vala does not pull in every
 * mutter-clutter-rpc generated header; declare symbols the Vala backend emits.
 */
#pragma once

#include <glib.h>

typedef struct _ClutterActor ClutterActor;
typedef enum {
	CLUTTER_ROTATE_AXIS_X_AXIS,
	CLUTTER_ROTATE_AXIS_Y_AXIS,
	CLUTTER_ROTATE_AXIS_Z_AXIS,
	CLUTTER_ROTATE_AXIS_y_axis = CLUTTER_ROTATE_AXIS_Y_AXIS
} ClutterRotateAxis;

ClutterActor *clutter_actor_new(void);
void actor_set_rotation_angle_y_gprop(ClutterActor *self, double value);
void clutter_actor_set_rotation_angle(
	ClutterActor *self,
	ClutterRotateAxis axis,
	double angle);
void clutter_actor_set_translation(
	ClutterActor *self,
	float tx,
	float ty,
	float tz);

void gsr_client_clutter_batch_set_enabled(gboolean on);
void gsr_client_clutter_batch_flush_all_deferred(GError **error);