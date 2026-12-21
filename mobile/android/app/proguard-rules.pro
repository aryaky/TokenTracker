# WorkManager initializes its Room DB via reflection (WorkDatabase impl +
# GeneratedImplementation). R8 shrinking the release APK strips/renames those
# and the app crashes at process start: "Failed to create an instance of class
# androidx.work.impl.WorkDatabase.canonicalName". Keep rules from the known
# androidx/work#3694 workaround.
-keep class * extends androidx.room.RoomDatabase { <init>(); }
-dontwarn androidx.room.paging.**

# WorkManager instantiates workers AND input mergers by class name via
# reflection (the names are persisted in its Room DB). R8 stripped
# OverwritingInputMerger's <init> in the release build, so every work spec
# failed before doWork ran ("Trouble instantiating
# androidx.work.OverwritingInputMerger"). Keep everything WorkManager can
# reflect into.
-keep class * extends androidx.work.Worker { <init>(); }
-keep class * extends androidx.work.ListenableWorker { <init>(); }
-keep class * implements androidx.work.InputMerger { <init>(); }
-keep class androidx.work.impl.** { *; }
