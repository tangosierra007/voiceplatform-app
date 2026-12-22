# WorkManager (the re-register job): Room builds its database by reflection from
# the no-argument constructor. Room 2.6.1's own rule keeps the class only, and
# R8's full mode then drops the constructor: a release build crashes at launch.
# THROWAWAY (task 3238): the keep rule is removed on purpose, to prove the
# release-launch job fails. Never merge.
