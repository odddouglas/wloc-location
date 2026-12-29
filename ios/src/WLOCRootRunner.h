#import <Foundation/Foundation.h>

void wloc_show_trustd_entitlements(void);
NSString *wloc_run_root_helper(NSString *command, BOOL *success);
int wloc_helper_power_command(const char *command);
BOOL wloc_trigger_device_power(BOOL shutdownInsteadOfReboot);
