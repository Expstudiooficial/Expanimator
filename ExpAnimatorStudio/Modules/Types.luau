--!strict
-- ExpAnimator Studio — Types: exported Luau types for the project data model
-- These are type-only exports; the runtime data model is defined in SPEC.md section 3.

export type SerializedValue = {
	t: string, -- "CF" | "V3" | "C3" | "N" | "B" | "S"
	p: { number }?,
	v: { number }?,
	r: { number }?,
}

export type KeyframeData = {
	Id: string,
	Frame: number,
	Value: any,
	Easing: string,
	Direction: string,
	Bezier: { number }?,
	Data: { [string]: any }?,
}

export type ChannelData = {
	Name: string,
	Keys: { KeyframeData },
}

export type ParentBinding = {
	TargetPath: { string }?,
	Target: Instance?,
	FrameA: number,
	FrameB: number,
}

export type TrackData = {
	Id: string,
	Name: string,
	Kind: string,
	Category: string,
	TargetPath: { string }?,
	Target: Instance?,
	Children: { TrackData },
	ParentId: string?,
	Expanded: boolean,
	Solo: boolean,
	Muted: boolean,
	Locked: boolean,
	Color: Color3,
	Channels: { [string]: ChannelData },
	ParentBindings: { ParentBinding }?,
}

export type ProjectData = {
	Name: string,
	FPS: number,
	TotalFrames: number,
	LoopEnabled: boolean,
	LoopIn: number,
	LoopOut: number,
	PlaybackFrame: number,
	Playing: boolean,
	Speed: number,
	Priority: Enum.AnimationPriority,
	Tracks: { TrackData },
}

export type RigJointEntry = {
	Name: string,
	Motor: Motor6D?,
	Part0: BasePart?,
	Part1: BasePart?,
	Rest0: CFrame,
	Rest1: CFrame,
}

export type RigBoneEntry = {
	Name: string,
	Bone: Bone,
}

export type RigData = {
	Model: Model?,
	RigType: string, -- "R6" | "R15" | "Custom" | "Skinned"
	Joints: { [string]: RigJointEntry },
	Bones: { [string]: RigBoneEntry },
	FaceControls: Instance?,
	Order: { string },
	Mirror: { [string]: string },
	Humanoid: Humanoid?,
}

export type PoseMap = { [string]: CFrame }

export type WiggleConfig = {
	Wave: string?, -- "Sine" | "Triangle" | "Perlin"
	Frequency: number?,
	Amplitude: number?,
	Angular: boolean?,
	Axis: { X: boolean?, Y: boolean?, Z: boolean? }?,
	FalloffIn: number?,
	FalloffOut: number?,
	FalloffRange: { number }?,
}

export type Ctx = {
	Widget: DockWidgetPluginGui,
	Theme: any,
	AudioHost: Frame,
	Notify: (message: string, kind: string?) -> (),
	Core: {
		Changed: BindableEvent,
		FrameChanged: BindableEvent,
		RigChanged: BindableEvent,
	},
}

export type OnMarkerFn = (track: TrackData, markerData: { [string]: any }, frame: number) -> ()

return nil
