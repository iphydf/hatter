#ifndef NOTIFICATIONS_IOS_H
#define NOTIFICATIONS_IOS_H

#import <Foundation/Foundation.h>

typedef void (^NotificationAnswer)(BOOL allowed, NSError *error);

/* Ask the user to allow alerts, sounds and the number on the icon. iOS shows
 * the question only once, so all callers must ask for the same. Call this on the
 * main thread, which also gets the answer. */
void ask_for_notifications(NotificationAnswer answer);

#endif /* NOTIFICATIONS_IOS_H */
