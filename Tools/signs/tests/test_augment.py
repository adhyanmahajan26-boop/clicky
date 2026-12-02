import numpy as np
import pytest

from signs.augment import (
    AugmentSettings,
    augment_clip,
    drop_hand_for_stretch,
    jitter_joints,
    mirror,
    resample_time,
    rotate,
    scale,
    shift,
    stretch_x,
    trim_ends,
)
from signs.features import compute_features
from signs.landmarks import (
    CONFIDENCE,
    LEFT_HAND_START,
    LEFT_SHOULDER,
    MOUTH_LEFT_CORNER,
    MOUTH_RIGHT_CORNER,
    RIGHT_HAND_START,
    RIGHT_SHOULDER,
)
from synthetic_signs import wrist_trajectory_clip


def example_clip(frame_count=24, seed=0):
    clip = wrist_trajectory_clip(0, frame_count, np.random.default_rng(seed))
    clip[5:8, 30] = 0.0  # a few missing points
    return clip


def assert_missing_points_are_zero(clip):
    missing = clip[:, :, CONFIDENCE] <= 0
    assert np.all(clip[missing] == 0)


def test_mirror_twice_is_identity():
    clip = example_clip()
    twice_mirrored = mirror(mirror(clip))
    np.testing.assert_allclose(twice_mirrored, clip, atol=1e-6)
    np.testing.assert_array_equal(twice_mirrored[:, :, CONFIDENCE], clip[:, :, CONFIDENCE])


def test_mirror_swaps_sides_and_seen_flags():
    clip = example_clip()  # right hand only
    mirrored = mirror(clip)
    assert np.all(mirrored[:, RIGHT_HAND_START : RIGHT_HAND_START + 21, CONFIDENCE] == 0)
    np.testing.assert_allclose(mirrored[:, LEFT_HAND_START, 0], 1.0 - clip[:, RIGHT_HAND_START, 0], atol=1e-6)
    np.testing.assert_allclose(mirrored[:, LEFT_SHOULDER, 0], 1.0 - clip[:, RIGHT_SHOULDER, 0], atol=1e-6)
    np.testing.assert_allclose(mirrored[:, MOUTH_RIGHT_CORNER, 0], 1.0 - clip[:, MOUTH_LEFT_CORNER, 0], atol=1e-6)
    original_features = compute_features(clip)
    mirrored_features = compute_features(mirrored)
    np.testing.assert_array_equal(mirrored_features[:, 114], original_features[:, 115])
    np.testing.assert_array_equal(mirrored_features[:, 115], original_features[:, 114])
    assert_missing_points_are_zero(mirrored)


def test_spatial_changes_keep_missing_points_and_rotation_keeps_distances():
    clip = example_clip()
    for changed in (rotate(clip, 12.0), scale(clip, 1.15), stretch_x(clip, 1.3), shift(clip, 0.05, -0.02)):
        assert changed.shape == clip.shape
        np.testing.assert_array_equal(changed[:, :, CONFIDENCE], clip[:, :, CONFIDENCE])
        assert_missing_points_are_zero(changed)
    rotated = rotate(clip, 12.0)
    original_distance = np.linalg.norm(clip[:, 0, :2] - clip[:, 9, :2], axis=1)
    rotated_distance = np.linalg.norm(rotated[:, 0, :2] - rotated[:, 9, :2], axis=1)
    np.testing.assert_allclose(rotated_distance, original_distance, atol=1e-5)
    # Rotation, scale and shift don't change the hand's shape features (only its tilt, for rotation).
    np.testing.assert_allclose(compute_features(shift(clip, 0.05, 0.03)), compute_features(clip), atol=1e-4)
    np.testing.assert_allclose(compute_features(scale(clip, 1.2)), compute_features(clip), atol=1e-4)


def test_time_resampling_lengths_and_no_blending_with_missing():
    clip = example_clip(20)
    assert resample_time(clip, 1.4).shape[0] == 28
    assert resample_time(clip, 0.7).shape[0] == 14
    resampled = resample_time(clip, 1.37)
    assert_missing_points_are_zero(resampled)
    seen_confidences = resampled[:, :, CONFIDENCE][resampled[:, :, CONFIDENCE] > 0]
    assert np.all(seen_confidences >= 0.79), "a point is only blended between two seen frames"
    np.testing.assert_allclose(resample_time(clip, 1.0), clip, atol=1e-6)


def test_trim_drop_and_jitter():
    clip = example_clip(20)
    assert trim_ends(clip, 6, 6, fewest_frames_kept=10).shape[0] == 10
    dropped = drop_hand_for_stretch(clip, RIGHT_HAND_START, 3, 4)
    assert np.all(dropped[3:7, 0:21] == 0) and np.all(dropped[7, 0:21, CONFIDENCE] > 0)
    jittered = jitter_joints(clip, np.random.default_rng(1), 0.03, 0.05)
    assert_missing_points_are_zero(jittered)
    assert 0 < np.abs(jittered - clip).max() < 0.05


def test_augment_clip_is_seeded_and_safe():
    clip = example_clip(30)
    settings = AugmentSettings(
        mirror_probability=1, rotation_probability=1, scale_probability=1, x_stretch_probability=1,
        shift_probability=1, jitter_probability=1, time_scale_probability=1, trim_probability=1,
        hand_drop_probability=1, frame_drop_probability=1, joint_drop_probability=1,
    )
    first = augment_clip(clip, np.random.default_rng(5), settings, picture_aspect=4 / 3)
    second = augment_clip(clip, np.random.default_rng(5), settings, picture_aspect=4 / 3)
    np.testing.assert_array_equal(first, second)
    assert first.dtype == np.float32 and first.shape[1:] == (61, 3) and first.shape[0] >= settings.fewest_frames_kept
    assert_missing_points_are_zero(first)
    np.testing.assert_array_equal(clip, example_clip(30)), "the input is never changed"
    for seed in range(20):
        compute_features(augment_clip(clip, np.random.default_rng(seed), AugmentSettings()))


# ---- changes of the person, not the sign (round 7) ----

def _standing_person(frame_count=5):
    from signs.landmarks import LEFT_SHOULDER, RIGHT_SHOULDER, empty_clip
    clip = empty_clip(frame_count)
    clip[:, LEFT_SHOULDER] = [0.6, 0.4, 1]
    clip[:, RIGHT_SHOULDER] = [0.4, 0.4, 1]
    clip[:, 49] = [0.65, 0.55, 1]  # left elbow
    clip[:, 50] = [0.35, 0.55, 1]
    clip[:, 51] = [0.62, 0.45, 1]  # left body wrist
    clip[:, 52] = [0.38, 0.45, 1]
    for joint in range(21):
        clip[:, 0 + joint] = [0.38 + joint * 0.003, 0.45 - joint * 0.004, 1]   # right hand at its body wrist
        clip[:, 21 + joint] = [0.62 - joint * 0.003, 0.45 - joint * 0.004, 1]
    clip[2, 21:42] = 0  # the left hand not seen in one frame
    return clip


def test_bone_lengths_change_the_body_and_carry_the_hands_along():
    from signs.augment import change_bone_lengths
    clip = _standing_person()
    wider = change_bone_lengths(clip, 1.2, 1.0, 1.0, 1.0)
    width = lambda c: abs(c[0, 47, 0] - c[0, 48, 0])
    assert abs(width(wider) / width(clip) - 1.2) < 1e-5
    # the right hand moved with its shoulder
    assert abs((wider[0, 0, 0] - clip[0, 0, 0]) - (wider[0, 48, 0] - clip[0, 48, 0])) < 1e-6
    longer_forearm = change_bone_lengths(clip, 1.0, 1.0, 1.3, 1.0)
    forearm = lambda c: np.linalg.norm(c[0, 52, :2] - c[0, 50, :2])
    assert abs(forearm(longer_forearm) / forearm(clip) - 1.3) < 1e-5
    bigger_hand = change_bone_lengths(clip, 1.0, 1.0, 1.0, 1.1)
    hand = lambda c: np.linalg.norm(c[0, 12, :2] - c[0, 0, :2])
    assert abs(hand(bigger_hand) / hand(clip) - 1.1) < 1e-5
    # a point not seen stays exactly unseen
    assert (bigger_hand[2, 21:42] == 0).all()


def test_turning_a_hand_keeps_its_shape_about_the_wrist():
    from signs.augment import turn_hand
    clip = _standing_person()
    turned = turn_hand(clip, 0, 30.0)
    before = np.linalg.norm(clip[:, 1:21, :2] - clip[:, :1, :2], axis=2)
    after = np.linalg.norm(turned[:, 1:21, :2] - turned[:, :1, :2], axis=2)
    np.testing.assert_allclose(before, after, atol=1e-5)
    assert not np.allclose(turned[:, 5:21, :2], clip[:, 5:21, :2])
    np.testing.assert_allclose(turned[:, 21:], clip[:, 21:])  # the other hand untouched


def test_camera_height_narrows_what_is_lower_in_the_picture():
    from signs.augment import change_camera_height
    clip = _standing_person()
    changed = change_camera_height(clip, 0.5)
    # elbows (lower than the shoulders) come in, shoulders stay
    np.testing.assert_allclose(changed[:, 47:49], clip[:, 47:49], atol=1e-6)
    assert abs(changed[0, 49, 0] - 0.5) < abs(clip[0, 49, 0] - 0.5)


def test_camera_turn_makes_the_near_side_taller_and_the_far_side_shorter():
    from signs.augment import turn_camera
    clip = _standing_person()
    turned = turn_camera(clip, 0.5)
    # the shoulders sit on the shoulder line: only their widths change
    np.testing.assert_allclose(turned[:, [LEFT_SHOULDER, RIGHT_SHOULDER], 1], clip[:, [LEFT_SHOULDER, RIGHT_SHOULDER], 1], atol=1e-6)
    centre_x = (clip[0, LEFT_SHOULDER, 0] + clip[0, RIGHT_SHOULDER, 0]) / 2
    shoulder_y = clip[0, LEFT_SHOULDER, 1]
    larger_x_elbow, smaller_x_elbow = (49, 50) if clip[0, 49, 0] > centre_x else (50, 49)
    # the elbow on the side turned towards hangs further below the shoulders, the other one less far
    assert turned[0, larger_x_elbow, 1] - shoulder_y > clip[0, larger_x_elbow, 1] - shoulder_y
    assert turned[0, smaller_x_elbow, 1] - shoulder_y < clip[0, smaller_x_elbow, 1] - shoulder_y
    # widths shrink about the middle; unseen points stay exactly zero
    assert abs(turned[0, larger_x_elbow, 0] - centre_x) < abs(clip[0, larger_x_elbow, 0] - centre_x)
    assert_missing_points_are_zero(turned)
    np.testing.assert_allclose(turn_camera(clip, 0.0), clip, atol=1e-6)


def test_uneven_speed_keeps_the_frame_count_and_both_ends():
    from signs.augment import warp_time
    clip = _standing_person(20)
    clip[:, 0, 0] = np.linspace(0.3, 0.5, 20)  # the right wrist moves steadily
    warped = warp_time(clip, np.random.default_rng(3), 0.5)
    assert warped.shape == clip.shape
    np.testing.assert_allclose(warped[[0, -1], 0, 0], clip[[0, -1], 0, 0], atol=1e-6)
    assert not np.allclose(warped[:, 0, 0], clip[:, 0, 0])
    assert (np.diff(warped[:, 0, 0]) >= -1e-7).all()  # still moving one way: time only reshaped


def test_person_changes_are_off_unless_asked_for():
    from signs.augment import AugmentSettings
    settings = AugmentSettings()
    assert settings.bone_length_probability == 0 and settings.time_warp_probability == 0
    on = settings.with_person_changes(["bones", "time_warp"])
    assert on.bone_length_probability == 0.5 and on.time_warp_probability == 0.5 and on.hand_turn_probability == 0
    with pytest.raises(ValueError):
        settings.with_person_changes(["height"])
    stronger = settings.with_person_changes(["camera_turn", "speed", "hand_dropout"])
    assert stronger.camera_turn_probability == 0.5 and stronger.time_scale_probability == 0.8
    assert stronger.hand_drop_probability == 0.5 and stronger.longest_hand_drop_frames == 10
    assert settings.camera_turn_probability == 0 and settings.time_scale_probability == 0.5
    assert settings.mirror_probability == 0.5, "left-handed signing: every run already mirrors half the clips"


# ---- changes of the camera, not the person ----

def _whole_body_signer(frame_count=30, low_hand_frames=10):
    """A signer seen whole in a 16:9 picture (as INCLUDE films them): head, shoulders, elbows, hips, and a right hand
    that starts low, at hip height, then signs at the chest."""
    from signs.landmarks import empty_clip
    from signs.make_golden import place_hand
    clip = empty_clip(frame_count)
    body = {42: (0.50, 0.22), 43: (0.51, 0.20), 44: (0.49, 0.20), 45: (0.52, 0.21), 46: (0.48, 0.21),
            47: (0.55, 0.35), 48: (0.45, 0.35), 49: (0.57, 0.50), 50: (0.43, 0.50), 51: (0.56, 0.60),
            52: (0.44, 0.60), 53: (0.53, 0.68), 54: (0.47, 0.68)}
    for frame in range(frame_count):
        for point, place in body.items():
            clip[frame, point] = (*place, 0.9)
        wrist = (0.46, 0.62) if frame < low_hand_frames else (0.48 + 0.002 * frame, 0.40)
        place_hand(clip, frame, RIGHT_HAND_START, wrist, 0.03)
    return clip


def test_framing_crops_to_head_and_chest_and_measures_in_the_crop():
    from signs.augment import frame_closer
    from signs.landmarks import LEFT_HIP, RIGHT_HIP
    clip = _whole_body_signer()
    framed, aspect = frame_closer(clip, 16 / 9, 1.7, portrait=False, shoulder_line=0.7, offset=0.0)
    assert abs(aspect - 4 / 3) < 1e-9
    assert framed.shape == clip.shape and framed.dtype == np.float32
    # the shoulders sit on the shoulder line, either side of the middle, 1 / 1.7 of the width apart
    np.testing.assert_allclose(framed[:, LEFT_SHOULDER, 1], 0.7, atol=1e-5)
    np.testing.assert_allclose((framed[:, LEFT_SHOULDER, 0] + framed[:, RIGHT_SHOULDER, 0]) / 2, 0.5, atol=1e-5)
    np.testing.assert_allclose(framed[:, LEFT_SHOULDER, 0] - framed[:, RIGHT_SHOULDER, 0], 1 / 1.7, atol=1e-5)
    # hips, elbows, and the hand while it is low are out of the picture: unseen, exactly zero
    assert (framed[:, [LEFT_HIP, RIGHT_HIP, 49, 50]] == 0).all()
    assert (framed[:10, RIGHT_HAND_START : RIGHT_HAND_START + 21] == 0).all()
    assert (framed[10:, RIGHT_HAND_START, CONFIDENCE] > 0).all()
    seen = framed[:, :, CONFIDENCE] > 0
    assert (framed[seen][:, :2] >= 0).all() and (framed[seen][:, :2] <= 1).all()
    assert_missing_points_are_zero(framed)
    # features made with the crop's shape: no hips, shoulders flagged, the hand where it signs
    features = compute_features(framed, 4, 3)
    assert (features[:, 88 + 2 * 11 : 88 + 2 * 13] == 0).all()
    assert (features[:, 116] == 1).all() and (features[:10, 114] == 0).all() and (features[10:, 114] == 1).all()


def test_framing_portrait_offset_and_no_shoulders():
    from signs.augment import frame_closer
    from signs.landmarks import LEFT_HIP
    clip = _whole_body_signer()
    framed, aspect = frame_closer(clip, 16 / 9, 3.0, portrait=True, shoulder_line=0.3, offset=0.1)
    assert abs(aspect - 3 / 4) < 1e-9
    np.testing.assert_allclose((framed[:, LEFT_SHOULDER, 0] + framed[:, RIGHT_SHOULDER, 0]) / 2, 0.4, atol=1e-5)
    assert (framed[:, LEFT_HIP, CONFIDENCE] > 0).all(), "a tall, wide phone picture can still show the hips"
    without_shoulders = clip.copy()
    without_shoulders[:, RIGHT_SHOULDER] = 0
    assert frame_closer(without_shoulders, 16 / 9, 2.0, False, 0.5, 0.0) is None


def test_framing_in_augment_often_hides_the_hips_and_sometimes_the_hands():
    from signs.augment import augment_clip_and_picture
    from signs.landmarks import LEFT_HIP, RIGHT_HIP
    clip = _whole_body_signer()
    only_framing = AugmentSettings(**{name: 0 for name in (
        "mirror_probability", "rotation_probability", "scale_probability", "x_stretch_probability",
        "shift_probability", "jitter_probability", "time_scale_probability", "trim_probability",
        "hand_drop_probability", "frame_drop_probability", "joint_drop_probability")}).with_camera_changes(["framing"], 1.0)
    hips_hidden = hands_cut = 0
    for seed in range(200):
        framed, aspect = augment_clip_and_picture(clip, np.random.default_rng(seed), only_framing, 16 / 9)
        assert aspect is not None and min(abs(aspect - 4 / 3), abs(aspect - 3 / 4)) < 1e-9
        assert_missing_points_are_zero(framed)
        hips_hidden += (framed[:, [LEFT_HIP, RIGHT_HIP], CONFIDENCE] == 0).all()
        # a low hand cut by the bottom edge leaves the stretch shorter (the app trims to the frames with a hand)
        hands_cut += framed.shape[0] < clip.shape[0]
        compute_features(framed, aspect, 1.0)
    assert hips_hidden > 100, hips_hidden
    assert 10 < hands_cut < 190, hands_cut


def test_holding_the_last_sign_frame():
    from signs.augment import hold_end
    clip = _whole_body_signer(20, low_hand_frames=0)
    clip[17:, RIGHT_HAND_START : RIGHT_HAND_START + 21] = 0  # the hand already down in the last 3 frames
    held = hold_end(clip, 45)
    assert held.shape[0] == 20 + 45
    np.testing.assert_array_equal(held[:17], clip[:17])
    np.testing.assert_array_equal(held[17:62], np.repeat(clip[16:17], 45, axis=0))
    np.testing.assert_array_equal(held[62:], clip[17:])
    from signs.landmarks import empty_clip
    np.testing.assert_array_equal(hold_end(empty_clip(5), 30), empty_clip(5))


def test_hold_in_augment_lasts_one_to_three_seconds():
    from signs.augment import augment_clip_and_picture
    clip = _whole_body_signer(40, low_hand_frames=0)
    settings = AugmentSettings(trim_probability=0, time_scale_probability=0, frame_drop_probability=0).with_camera_changes(["hold"], 1.0)
    lengths = [augment_clip_and_picture(clip, np.random.default_rng(seed), settings)[0].shape[0] for seed in range(50)]
    assert min(lengths) >= 40 + 30 and max(lengths) <= 40 + 90 and len(set(lengths)) > 10


def test_burst_losses_keep_the_first_frame_and_lose_runs():
    from signs.augment import burst_frame_losses
    delivered = burst_frame_losses(300, np.random.default_rng(1), keep_chance=0.9, gap_start_rate=0.1,
                                   shortest_gap_frames=5, longest_gap_frames=5)
    assert delivered[0] and 0.3 < delivered.mean() < 0.9
    lost_runs = np.diff(np.concatenate([[0], (~delivered).astype(int), [0]]))
    run_lengths = np.nonzero(lost_runs == -1)[0] - np.nonzero(lost_runs == 1)[0]
    assert run_lengths.max() >= 5
    assert burst_frame_losses(50, np.random.default_rng(1), 1.0, 0.0, 3, 6).all()


def test_lost_frames_are_brought_back_to_30_a_second_like_the_app():
    from signs.augment import lose_frames_and_retime
    from signs.frame_rate import resample_to_30_per_second
    clip = _whole_body_signer(31, low_hand_frames=0)
    clip[:, RIGHT_HAND_START, 0] = np.linspace(0.40, 0.70, 31)  # the wrist moves steadily right
    delivered = np.ones(31, dtype=bool)
    delivered[5:15] = False  # a third of a second lost: the rate falls to 21 a second
    retimed = lose_frames_and_retime(clip, delivered)
    # the app sees 21 frames over a second and brings them back to 31 frames at 30 a second
    assert retimed.shape[0] == 31
    np.testing.assert_allclose(retimed[:, RIGHT_HAND_START, 0], clip[:, RIGHT_HAND_START, 0], atol=1e-5)
    np.testing.assert_array_equal(
        retimed, resample_to_30_per_second(clip[delivered], np.nonzero(delivered)[0] / 30.0))
    # a frame or two lost keeps the rate in 27-33, which the app leaves as it came (one frame shorter)
    one_lost = np.ones(31, dtype=bool)
    one_lost[10] = False
    np.testing.assert_array_equal(lose_frames_and_retime(clip, one_lost), clip[one_lost])


def test_camera_changes_are_off_unless_asked_for_and_seeded():
    from signs.augment import augment_clip_and_picture
    settings = AugmentSettings()
    assert settings.framing_probability == settings.hold_probability == settings.gaps_probability == 0
    on = settings.with_camera_changes(["framing", "gaps"])
    assert on.framing_probability == 0.5 and on.gaps_probability == 0.5 and on.hold_probability == 0
    with pytest.raises(ValueError):
        settings.with_camera_changes(["zoom"])
    clip = _whole_body_signer(40)
    # turned off: augment_clip's clip, and no new picture
    np.testing.assert_array_equal(augment_clip(clip, np.random.default_rng(3), settings, 16 / 9),
                                  augment_clip_and_picture(clip, np.random.default_rng(3), settings, 16 / 9)[0])
    assert augment_clip_and_picture(clip, np.random.default_rng(3), settings, 16 / 9)[1] is None
    everything = settings.with_camera_changes(["framing", "hold", "gaps"], 1.0)
    for seed in range(30):
        first = augment_clip_and_picture(clip, np.random.default_rng(seed), everything, 16 / 9)
        second = augment_clip_and_picture(clip, np.random.default_rng(seed), everything, 16 / 9)
        np.testing.assert_array_equal(first[0], second[0])
        assert first[1] == second[1]
        assert first[0].dtype == np.float32 and first[0].shape[1:] == (61, 3)
        assert_missing_points_are_zero(first[0])
        compute_features(first[0], first[1] or 16 / 9, 1.0)
    np.testing.assert_array_equal(clip, _whole_body_signer(40)), "the input is never changed"


def test_lower_body_hides_hips_always_and_elbows_or_body_wrists_sometimes():
    from signs.augment import augment_clip_and_picture, hide_points
    from signs.landmarks import LEFT_HIP, RIGHT_HIP
    clip = _whole_body_signer()
    hidden = hide_points(clip, [LEFT_HIP, 49])
    assert (hidden[:, [LEFT_HIP, 49]] == 0).all()
    np.testing.assert_array_equal(np.delete(hidden, [LEFT_HIP, 49], axis=1), np.delete(clip, [LEFT_HIP, 49], axis=1))
    settings = AugmentSettings(joint_drop_probability=0, jitter_probability=0).with_camera_changes(["lower_body"], 1.0)
    elbows_hidden = body_wrists_hidden = 0
    for seed in range(100):
        out = augment_clip_and_picture(clip, np.random.default_rng(seed), settings, 16 / 9)[0]
        assert (out[:, [LEFT_HIP, RIGHT_HIP]] == 0).all()
        assert (out[:, [47, 48], CONFIDENCE] > 0).all(), "shoulders stay"
        elbows_hidden += (out[:, 49] == 0).all()
        body_wrists_hidden += (out[:, 51] == 0).all()
        features = compute_features(out, 16 / 9, 1.0)
        assert (features[:, 88 + 2 * 11 : 88 + 2 * 13] == 0).all()
    assert 50 < elbows_hidden < 90 and 30 < body_wrists_hidden < 70


def test_no_body_hides_every_body_point_and_keeps_the_hands():
    from signs.augment import augment_clip_and_picture
    from signs.landmarks import BODY_POINT_COUNT, BODY_START
    clip = _whole_body_signer()
    settings = AugmentSettings(joint_drop_probability=0, jitter_probability=0, hand_drop_probability=0).with_camera_changes(["no_body"], 1.0)
    for seed in range(20):
        out = augment_clip_and_picture(clip, np.random.default_rng(seed), settings, 16 / 9)[0]
        assert (out[:, BODY_START:BODY_START + BODY_POINT_COUNT] == 0).all()
        assert (out[:, 0:42, CONFIDENCE] > 0).any(), "the hands stay"
        features = compute_features(out, 16 / 9, 1.0)
        assert (features[:, 116] == 0).all(), "no shoulders seen"
    unchanged = augment_clip_and_picture(clip, np.random.default_rng(0), AugmentSettings(), 16 / 9)[0]
    assert (unchanged[:, BODY_START:BODY_START + BODY_POINT_COUNT, CONFIDENCE] > 0).any(), "off unless asked for"


def test_hands_only_hides_every_body_point_and_keeps_the_hands():
    from signs.augment import augment_clip_and_picture
    from signs.landmarks import BODY_POINT_COUNT, BODY_START
    clip = _whole_body_signer()
    settings = AugmentSettings(**{name: 0 for name in (
        "mirror_probability", "rotation_probability", "scale_probability", "x_stretch_probability",
        "shift_probability", "jitter_probability", "time_scale_probability", "trim_probability",
        "hand_drop_probability", "frame_drop_probability", "joint_drop_probability")}).with_camera_changes(["hands_only"], 1.0)
    assert settings.hands_only_probability == 0.25
    hidden = 0
    for seed in range(100):
        out, _ = augment_clip_and_picture(clip, np.random.default_rng(seed), settings, 16 / 9)
        if (out[:, BODY_START:BODY_START + BODY_POINT_COUNT] == 0).all():
            hidden += 1
            np.testing.assert_allclose(out[:, RIGHT_HAND_START:RIGHT_HAND_START + 21], clip[:, RIGHT_HAND_START:RIGHT_HAND_START + 21])
    assert 10 <= hidden <= 45
    assert AugmentSettings().hands_only_probability == 0
