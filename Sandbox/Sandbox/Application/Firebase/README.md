# Firebase configuration of the Sandbox

Put the `GoogleService-Info.plist` of a Firebase project here to receive push notifications through Firebase Cloud
Messaging (FCM). Without it, the Sandbox registers its device with its APNs token.

The file is not committed (see `.gitignore`). The Firebase project needs an iOS app with the bundle ID of the Sandbox,
and the APNs authentication key (Cloud Messaging settings). The ReachFive account needs the FCM provider, set up
with a service account key of the same project.
