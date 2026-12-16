export function OpenHootIcon({ size, tile = false }: { size: number; tile?: boolean }) {
  return (
    <img
      src={tile ? "/brand/icon.svg" : "/brand/mark.svg"}
      className={tile ? undefined : "brightness-0 invert"}
      width={size}
      height={size}
      alt=""
      draggable={false}
    />
  );
}
