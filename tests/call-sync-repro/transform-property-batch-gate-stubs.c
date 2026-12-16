/*
 * transform-property-batch-gate links gsr-rpc + mutter-clutter-rpc only.
 * register() and the clutter stub still reference shell / meta / st symbols
 * that gsr-client resolves at load time; provide no-op stubs here.
 */
#include <glib-object.h>

void gsr_client_meta_register(void)
{
}

void gsr_client_st_register(void)
{
}

void gsr_client_shell_register(void)
{
}

void gsr_client_application_replace_alt_f2(void)
{
}

int shell_signals_connect(GObject *obj, const char *signal_name, int gjs_handler_id)
{
	(void)obj;
	(void)signal_name;
	(void)gjs_handler_id;
	return 0;
}

void shell_signals_disconnect(GObject *obj, const char *signal_name)
{
	(void)obj;
	(void)signal_name;
}

char **shell_signals_pending_signals;
int shell_signals_pending_signals_length1;
int _shell_signals_pending_signals_size_;