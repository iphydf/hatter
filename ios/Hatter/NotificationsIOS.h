#ifndef NOTIFICATIONS_IOS_H
#define NOTIFICATIONS_IOS_H

#import <Foundation/Foundation.h>

/* Ask the user to allow alerts, sounds and the number on the icon. iOS shows
 * the question only once, so all callers must ask for the same. */
void ask_for_notifications(void (^answer)(BOOL allowed, NSError *error));

#endif /* NOTIFICATIONS_IOS_H */
