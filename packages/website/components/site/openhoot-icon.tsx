export function OpenHootIcon({ size, tile = false }: { size: number; tile?: boolean }) {
  return (
    <img
      src={tile ? "/brand/icon.svg" : "/brand/mark.svg"}
      width={size}
      height={size}
      alt=""
      draggable={false}
    />
  );
}
